#!/usr/bin/env bash
# bin2chd.sh -- convert every cue/bin disc under the current directory to CHD,
# then delete the source directory ONLY when the CHD provably replaces it.
#
#     bin2chd              # DRY RUN: says what it would do, changes nothing
#     bin2chd --go         # actually convert and delete
#     bin2chd --go --keep  # convert, verify, but keep the sources
#
# NOT PS1-SPECIFIC despite where it was written: chdman createcd takes any
# cue/bin disc, so this is equally the Saturn, Mega CD, Dreamcast and PC Engine
# tool. RetroArch's disc cores read .chd — beetle-psx-hw, beetle-saturn,
# flycast, pcsx2, dosbox-pure — which is why the conversion is worth doing at
# all rather than leaving cue/bin in place.
#
# VERIFY AGAINST REDUMP FIRST, because --go deletes the source. chdman verify
# re-derives the CHD's own SHA1: it proves the file is intact, never that the
# source dump was good. igir can still check a CHD against the Redump DAT
# afterwards. And a CHD holds the sectors, and of the cue the tracks and gaps:
# CATALOG, ISRC, FLAGS, CD-TEXT and an INDEX past 01 go with the cue.
#
# THE RULE, one sentence: the CHD replaces the DIRECTORY THAT CONTAINS THE CUE,
# and is written into that directory's parent. That covers both usual
# layouts without special-casing either:
#
#   PS1/Game (USA)/Game (USA).cue          ->  PS1/Game (USA).chd
#   PS1/Game/Game (Disc 1)/… (Disc 1).cue  ->  PS1/Game/Game (Disc 1).chd
#
# so a single-disc folder collapses to one file beside the other CHDs, and a
# multi-disc folder keeps its own directory with the .m3u and gains CHDs where
# the Disc subdirectories were.
#
# NOTHING IS DELETED UNTIL ALL SIX HOLD:
#   1. chdman createcd exited 0
#   2. chdman verify passes on the result -- the CHD's own SHA1 re-derived, so
#      a truncated or interrupted conversion cannot pass
#   3. the output is not empty
#   4. the source directory contains NOTHING BUT the cue and the bins it
#      references. An extra file -- a save, a readme, a second cue, a nested
#      directory -- means the CHD does not replace the directory, so the
#      directory stays and the case is reported.
#   5. the CHD has as many frames as the bins: every bin has a track, of a known
#      sector size, and is a whole number of sectors. chdman drops what is past
#      the last whole sector, or has no track, and says nothing
#   6. the CHD is on disk (sync -f)
#
# Then the cue and its bins are deleted, and the directory if that empties it: a
# file that appeared during the conversion stays.
#
# M3U FILES ARE REWRITTEN, not deleted: a line naming a .cue is repointed to that
# cue's own CHD, when this run made it or when the cue is gone and the CHD is
# there. Any other line is left as it is and reported. A bare name is one: the
# cue's directory holds the playlist too, so it is kept and the line still works.

# SHELLCHECK: clean at default severity. With `-o all` it reports SC2312 on
# five process substitutions; each was checked and each fails SAFE:
#   * the cue and m3u enumerations (find | sort) — a truncated list converts
#     FEWER games and rewrites FEWER playlists. Nothing is deleted that was
#     not proven replaceable.
#   * cue_bins inside `mapfile -t want` — a truncated list makes MORE files
#     look like extras, so the source directory is KEPT.
#   * the lockfile cksum and the dry-run marker — cosmetic.
# The one enumeration where that reasoning does NOT hold — the directory
# listing that decides whether a source can be deleted — deliberately routes
# through a file so find's exit status is checkable. See the fail-closed note
# there.
set -euo pipefail
# Without this, errexit does not reach inside a compound command substitution
# such as x=$(cmd1; cmd2).
shopt -s inherit_errexit

# mapfile -d and inherit_errexit need Bash 4.4. On 3.2 (macOS) the failure would
# otherwise come partway through a destructive run.
if ((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] < 404)); then
  echo "needs Bash 4.4+ (this is ${BASH_VERSION})" >&2
  exit 1
fi

GO=false
KEEP=false
for a in "$@"; do
  case "$a" in
    --go) GO=true ;;
    --keep) KEEP=true ;;
    -h | --help)
      # Print from line 2 up to the first line of code.
      # Found by shape: once wrapped, the file opens with `set -o` lines.
      awk '/^#!/ { next } /^#/ { found = 1; sub(/^# ?/, ""); print; next } found { exit }' "$0"
      exit 0
      ;;
    *)
      printf 'unknown argument: %s\n' "$a" >&2
      exit 2
      ;;
  esac
done

command -v chdman > /dev/null || {
  echo "chdman not on PATH: pkgs.mame-tools is a runtimeInput, so this means the wrapper was bypassed" >&2
  exit 1
}

# One instance per tree. Two would lose nothing (the .part names are unique and
# verify gates every publish) but would convert every game twice. The lock is on
# the tree's path, and fd 9 closes on exit, so no stale lock remains.
if command -v flock > /dev/null; then
  lockfile="${TMPDIR:-/tmp}/bin2chd.$(id -u).$(printf '%s' "$PWD" | cksum | cut -d' ' -f1).lock"
  exec 9> "$lockfile"
  flock -n 9 || {
    echo "another bin2chd is already running in $PWD" >&2
    exit 1
  }
fi

converted=0
skipped=0
failed=0
# The CHDs a dry run would have written, and each converted cue's CHD, by the
# cue's absolute path: the playlists below follow it.
declare -A planned=() made=()

say() { printf '%s\n' "$*"; }
warn() { printf '%s\n' "$*" >&2; }

# Every file the cue names, one per line. Three quoting styles exist: FILE
# "x.bin", FILE 'x.bin' and bare FILE x.bin. Redump's cue sheets are CRLF, and
# an unstripped carriage return would make every bin look like an extra file.
cue_bins() {
  tr -d '\r' < "$1" | sed -n \
    -e 's/^[[:space:]]*FILE[[:space:]]\+"\([^"]*\)".*/\1/p' \
    -e "s/^[[:space:]]*FILE[[:space:]]\+'\([^']*\)'.*/\1/p" \
    -e 's/^[[:space:]]*FILE[[:space:]]\+\([^"'"'"'[:space:]]\+\)[[:space:]].*/\1/p'
}

# The frames of the cue's bins, or fails where they cannot be told: $1 the cue,
# then its bins.
cue_frames() {
  local cue=$1 dir i size frames=0
  local -a sector
  shift
  dir=$(dirname -- "$cue")
  # Each FILE's sector size, one per line; 0 with no track, an unknown one, or two.
  mapfile -t sector < <(tr -d '\r' < "$cue" | awk '
    BEGIN { n = split("MODE1/2048 MODE2/2048 MODE1/2352 MODE2/2352 AUDIO MODE2/2336", t)
            split("2048 2048 2352 2352 2352 2336", s); for (i = 1; i <= n; i++) size[t[i]] = s[i] }
    $1 == "FILE" { if (files++) print now + 0; now = "" }
    $1 == "TRACK" { this = size[$3] + 0; now = (now == "" || now == this) ? this : 0 }
    END { if (files) print now + 0 }')
  (($# > 0 && ${#sector[@]} == $#)) || return 1
  for ((i = 0; i < ${#sector[@]}; i++)); do
    size=$(stat -c %s -- "$dir/$1") || return 1
    ((sector[i] > 0 && size > 0 && size % sector[i] == 0)) || return 1
    frames=$((frames + size / sector[i]))
    shift
  done
  printf '%s' "$frames"
}

# The frames of a CHD's tracks, without the padding of a GD-ROM's.
chd_frames() {
  local info
  info=$(chdman info -v -i "$1" 2> /dev/null) || return 1
  grep -oE '(FRAMES|PAD):[0-9]+' <<< "$info" |
    awk -F: '{ sum += $1 == "PAD" ? -$2 : $2 } END { printf "%d", sum }'
}

while IFS= read -r -d '' cue; do
  dir=$(dirname -- "$cue")
  base=$(basename -- "$cue")
  base=${base%.*} # .cue in any case, as find matched it
  parent=$(dirname -- "$dir")
  out="$parent/$base.chd"

  if [[ -e $out || -n ${planned["$out"]:-} ]]; then
    warn "SKIP  $base -- $out already exists"
    skipped=$((skipped + 1))
    continue
  fi

  # 4. Does the CHD replace this directory?
  mapfile -t want < <(
    printf '%s\n' "$(basename -- "$cue")"
    cue_bins "$cue"
  )
  # chdman takes capitals only: a track or gap that it passes over would go with the cue.
  # Not by `grep -q` at the end of a pipe: it ends at the first match, and the pipe fails.
  keyword='^[[:space:]]*(FILE|TRACK|INDEX|PREGAP|POSTGAP)[[:space:]]'
  lower=$(grep -aiE "$keyword" -- "$cue" | grep -avE "$keyword" || true)
  if [[ -n $lower ]]; then
    warn "FAIL  $base -- the cue has a keyword that is not in capitals, which chdman passes over"
    failed=$((failed + 1))
    continue
  fi
  # Without both, chdman reads the sheet for ever.
  if ((${#want[@]} < 2)) || ! grep -qE '^[[:space:]]*TRACK[[:space:]]+"?0*[1-9]' -- "$cue"; then
    warn "FAIL  $base -- the cue names no FILE, or no TRACK"
    failed=$((failed + 1))
    continue
  fi
  # Fail closed: a process substitution would discard find's exit status, and a
  # partial listing would hide the files this check protects. Through a file the
  # status can be checked.
  listing=$(mktemp) || {
    warn "FAIL  $base -- mktemp"
    failed=$((failed + 1))
    continue
  }
  if ! (cd "$dir" && find . -mindepth 1 -printf '%P\0' | sort -z) > "$listing" 2> /dev/null; then
    warn "KEEP  $base -- could not list $dir/ completely; refusing to delete it"
    rm -f -- "$listing"
    listing=""
    have=()
    unlistable=true
  else
    mapfile -d '' have < "$listing"
    rm -f -- "$listing"
    unlistable=false
  fi
  extra=()
  for h in "${have[@]}"; do
    keep=false
    for w in "${want[@]}"; do [[ $h == "$w" ]] && keep=true && break; done
    $keep || extra+=("$h")
  done
  if [[ ${#extra[@]} -gt 0 ]]; then
    warn "KEEP  $base -- directory holds files the CHD does not replace: ${extra[*]}"
  fi
  # The tree root is never a game directory: for a cue loose at the top level
  # dir is ".", and removing it would take the whole library. Convert it, put
  # the CHD beside it, keep the source.
  rootcue=false
  [[ $dir == "." ]] && rootcue=true

  proven=true
  frames=$(cue_frames "$cue" "${want[@]:1}") || {
    proven=false
    warn "KEEP  $base -- a bin has no track, one of an unusual kind, or part of a sector: the CHD may lack some of it"
  }

  # One flag for all the reasons to keep the source, so that they cannot get
  # out of step with the deletion below.
  keepsrc=false
  { [[ ${#extra[@]} -gt 0 ]] || $unlistable || $rootcue || ! $proven; } && keepsrc=true
  $rootcue && warn "KEEP  $base -- cue is at the top level; the CHD cannot replace a directory"

  if ! $GO; then
    say "would convert  $cue"
    say "          ->   $out"
    # if/else, not `A && B || C` (SC2015): with a closed stdout `say` fails, and
    # both lines would run.
    if $keepsrc; then
      say "          but  KEEP $dir/"
    else
      say "          and  remove $dir/"
    fi
    planned["$out"]=1
    made["$(realpath -ms -- "$cue")"]=$out
    converted=$((converted + 1))
    continue
  fi

  say "converting  $base"
  # chdman writes to a .part file, and only a verified result is renamed into
  # place: a truncated "$out" from an interrupted run would pass the `already
  # exists` check above on the next one. $$ in the name keeps two instances
  # apart where flock is missing.
  part="$out.$$.part"
  trap 'rm -f -- "${part:?}"' EXIT
  # A signal ends the run, not just this game; exiting runs the EXIT trap.
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if ! chdman createcd -i "$cue" -o "$part" > /dev/null 2>&1; then
    warn "FAIL  $base -- chdman createcd failed; source untouched"
    rm -f -- "$part"
    trap - EXIT INT TERM
    failed=$((failed + 1))
    continue
  fi
  # 2 + 3. Verify before anything is removed.
  if ! chdman verify -i "$part" > /dev/null 2>&1; then
    warn "FAIL  $base -- chdman verify FAILED on the new CHD; removed it, source untouched"
    rm -f -- "$part"
    trap - EXIT INT TERM
    failed=$((failed + 1))
    continue
  fi
  if [[ ! -s $part ]]; then
    warn "FAIL  $base -- empty output; source untouched"
    rm -f -- "$part"
    trap - EXIT INT TERM
    failed=$((failed + 1))
    continue
  fi
  mv -- "$part" "$out"
  trap - EXIT INT TERM

  converted=$((converted + 1))
  made["$(realpath -ms -- "$cue")"]=$out
  if $KEEP || $keepsrc; then
    say "  verified; source kept"
  elif [[ $(chd_frames "$out" || true) != "$frames" ]]; then
    warn "KEEP  $base -- $out does not have the $frames frames of the bins; $dir/ kept"
  elif ! sync -f -- "$out"; then
    warn "KEEP  $base -- could not flush $out to disk; $dir/ kept"
  else
    # What was listed, and no more. The cue goes last, so that an interrupted
    # or failed deletion leaves no bin without its cue. One unremovable directory must not
    # end the run: its CHD is already verified and published.
    bins=()
    for h in "${have[@]}"; do
      [[ $dir/$h == "$cue" ]] || bins+=("$dir/$h")
    done
    if rm -f -- "${bins[@]}" && rm -f -- "$cue" && rmdir -- "$dir"; then
      say "  verified; removed $dir/"
    else
      warn "KEEP  $base -- CHD is good but $dir/ could not be removed, or holds a new file"
    fi
  fi
done < <(find . -type f -iname '*.cue' -print0 | sort -z)

# ── m3u repointing ────────────────────────────────────────────────────────────
# Runs after every conversion so the .chd files it looks for already exist.
while IFS= read -r -d '' m3u; do
  mdir=$(dirname -- "$m3u")
  changed=false
  newtext=""
  while IFS= read -r line || [[ -n $line ]]; do
    # Redump's m3u files are CRLF: with the carriage return the match below
    # fails, and the playlist keeps pointing at .cue files that were just
    # deleted.
    line=${line%$'\r'}
    if [[ ${line,,} == *.cue ]]; then
      cue=$line
      [[ $line == /* ]] || cue=$mdir/$line
      cue=$(realpath -ms -- "$cue")
      out=${made["$cue"]:-}
      if [[ -z $out && ! -e $cue ]]; then
        # Converted by an earlier run that did not reach this playlist.
        lb=${cue##*/}
        out=$(dirname -- "$(dirname -- "$cue")")/${lb%.*}.chd
        [[ -e $out ]] || out=""
      fi
      if [[ -n $out && $line == */* ]]; then
        if [[ $line == /* ]]; then
          newtext+=$(realpath -ms -- "$out")$'\n'
        else
          newtext+=$(realpath -ms --relative-to="$mdir" -- "$out")$'\n'
        fi
        changed=true
        continue
      fi
      warn "M3U   $m3u -- line left as is: $line"
    fi
    newtext+="$line"$'\n'
  done < "$m3u"
  if $changed; then
    if $GO; then
      # Write and rename: a truncating redirect interrupted halfway would leave
      # half a playlist, with the cue/bin sources already gone.
      mtmp="$m3u.tmp.$$"
      printf '%s' "$newtext" > "$mtmp"
      mv -- "$mtmp" "$m3u"
      say "m3u updated  $m3u"
    else
      say "would update m3u  $m3u"
    fi
  fi
done < <(find . -type f -iname '*.m3u' -print0 | sort -z)

say ""
say "converted=$converted skipped=$skipped failed=$failed$($GO || printf ' (DRY RUN -- nothing changed)')"

# A caller has to see that some games did not convert.
[[ $failed -eq 0 ]] || exit 1
