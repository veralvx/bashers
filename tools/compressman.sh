#!/usr/bin/env bash
# compressman.sh — convert games to their emulator-native compressed format, verify
# the result, prove it is lossless, and only then delete the sources. Also the reverse
# (--decompress), and a read-only report of what every file is (--validate).
#
# Consoles, by toolchain. Identification is by signature bytes, never by filename.
#   chdman -> CHD    ps1  ps2  saturn  dreamcast (dc)  megacd  psp
#   dolphin -> RVZ   wii  gamecube (gc)
#   zip -> ZIP       gb  gba  atari7800  atari800  atari2600  atari5200
#                    (a container the emulator never opens: RetroArch extracts it)
#   validate-only    n64  nds  3ds   (their emulators read the raw file; nothing to gain)
#   auto             every file routed by its own signature; see --console auto below
# atari2600 and atari5200 dumps carry NO signature: they are accepted only under their
# explicit --console and never guessed by auto.
#
# Run it from inside the directory that holds the games, or point it at one with
# --path DIR (or --path FILE, which converts that one file and nothing else). It
# handles, at the top level of that directory (and, with --recursive,
# below it):
#   archives         .zip .7z .rar .gz .xz .tar .tar.gz/.tgz .tar.xz/.txz holding one image
#                    (ps2: optionally with a .cue; wii: optionally split .wbf1…)
#   ps1 loose files  .cue + bins (multi-track ok), bare .bin/.img/.iso (generated .cue);
#                    .sbi (LibCrypt data) is kept and placed next to the CHD, under the
#                    CHD's name when it comes from an archive; CloneCD
#                    (.ccd/.img/.sub), Alcohol (.mds/.mdf), .pbp and .ecm are reported and
#                    kept: convert those to .cue/.bin first (chdman reads only cue/toc/gdi)
#   ps2 loose files  .iso .bin .img (bare .bin/.img get a generated .cue), .cue + bins;
#                    CloneCD and Alcohol sets are kept, as for ps1
#   saturn           as ps1 without .sbi
#   dreamcast        .gdi + track files (GD-ROM), Redump .cue + bins (needs the
#                    "REM HIGH-DENSITY AREA" marker for a GD-ROM layout; a cue without it
#                    is converted as a plain CD, right for MIL-CD, wrong for a GD-ROM dump —
#                    warned), bare images (MIL-CD); .cdi is kept (flycast reads it natively,
#                    chdman cannot convert it)
#   wii loose files  .iso .gcm .wbfs(+.wbf1…) .gcz .wia; .wad is reported and kept
#                    (WiiWare/VC installers are not disc images and cannot become RVZ);
#                    .ciso is reported and kept (dolphin-tool cannot convert it: convert
#                    it to .iso with wit first)
# A file that a .cue, .gdi, .ccd or .mds beside it references is never taken as an image of
# its own, whatever the console; nor is one named after a sheet with a missing reference.
# The exception is a sheet over one .iso, for the consoles that take no sheets.
#
# Safety model — a source is deleted ONLY after ALL of these succeed, in order:
#   1. the converter exits 0
#   2. the converter's own verify passes (chdman verify / dolphin-tool verify)
#   3. an independent lossless cross-check passes:
#        chdman: CHD logical size (DVD) or frame count (CD) equals the source image. A CD
#             whose cue does not let the frames be counted is converted, and its sources kept.
#             A CHD holds the sectors, and of the cue the tracks and gaps: CATALOG, ISRC, FLAGS,
#             CD-TEXT and an INDEX past 01 go with it (-k keeps the sources)
#        dolphin: SHA-1 of the source disc equals SHA-1 of the RVZ (dolphin-tool verify -a sha1);
#             for a WBFS the source is the plain ISO wit rebuilt from it (wit copy --raw is
#             byte-exact), or the original WBFS as Dolphin reads it for the built-in rebuild
#        zip: the member's CRC-32 and size in the central directory equal the source's
#   4. the output is atomically renamed from "<name>.<ext>.part" to "<name>.<ext>" and
#      flushed to disk (syncfs)
# Anything else — bad archive CRC, unexpected archive members, unrecognised image,
# not enough disk space, any non-zero exit — is logged loudly, the item is counted as
# FAILED, the sources are kept, and the script exits non-zero at the end.
# A finished ".chd"/".rvz"/".zip" in the directory is therefore always a complete, verified
# image. --decompress runs the same discipline in reverse: the compressed file is verified
# FIRST, extracted into scratch, cross-checked, moved into place, and only then deleted.
#
# Image layout is detected from the bytes, never from the extension:
#   ps2: 2048-byte sectors -> createdvd; 2352-byte raw sectors (CD games) -> createcd (+.cue)
#   wii: GameCube/Wii disc magic, WBFS, GCZ, CISO, WIA/RVZ; NKit images are refused
#
# Usage:  compressman.sh --console CONSOLE|auto [-p|--path DIR|FILE] [-r|--recursive [--flatten]]
#                        [-n|--dry-run] [-k|--keep] [--m3u] [--emulator NAME]
#                        [--decompress]
#                        [--validate [--dat-path FILE|DIR] [--output-format table|csv]]
#                        [-h|--help]
#   --console megacd     Mega CD / Sega CD discs (cue+bin)     -> CHD  (chdman createcd)
#   --console psp        PSP UMD images (.iso)                 -> CHD  (chdman createdvd -hs 2048,
#                                                                         as PPSSPP's docs require)
#   --console gb         Game Boy / Game Boy Color cartridges  -> ZIP  (zip -9; the emulator
#                        never sees the container -- RetroArch extracts it in the frontend)
#   --console gba        Game Boy Advance                     -> ZIP
#   --console atari7800  Atari 7800 (.a78 with header)        -> ZIP
#   --console atari800   Atari 8-bit (.atr .xex .car)         -> ZIP
#   --console atari2600  Atari 2600 (.a26 .bin)               -> ZIP  NO SIGNATURE: accepted
#   --console atari5200  Atari 5200 (.a52 .bin)               -> ZIP  by extension, never guessed
#   --console n64        Nintendo 64 (.z64 .v64 .n64)          VALIDATE ONLY: the emulators read
#   --console nds        Nintendo DS (.nds)                    the raw file, and a zip of a .3ds
#   --console 3ds        Nintendo 3DS (.3ds .cci)              of gigabytes helps nothing
#   --console auto       identify every file by its OWN signature and route it to the
#                        right console and toolchain; files no signature claims are left
#                        alone and listed. Consoles with no signature (atari2600,
#                        atari5200) are never guessed and need their explicit --console.
#                        Under --decompress the CONTAINER is what is identified. Cannot
#                        be combined with --emulator (a hint tunes settings within a
#                        console; the console is what auto derives).
#   --console CONSOLE  required. The console selects the tool chain and states which
#                     platform is expected; a disc identified as another platform (from its
#                     bytes: PLAYSTATION / SEGA SEGASATURN / SEGA SEGAKATANA, GameCube or
#                     Wii magic) is converted all the same but reported as misplaced
#   --validate                       REPORT ONLY, nothing written or deleted, no lock, no
#                                    log file: every file is identified by its own
#                                    signature -- inside a .chd (the first MiB is
#                                    extracted to a scratch file), an .rvz/.wia (the
#                                    disc header is stored plain at a fixed offset),
#                                    or an archive (the first member is peeked)
#                                    -- and a table says what each is and whether that
#                                    matches --console (auto: any known console counts).
#                                    Cannot be combined with --dry-run, --keep, --flatten
#                                    or --decompress. Exits 0 whenever the report was
#                                    produced; the summary line carries the verdict.
#   --dat-path FILE|DIR              for --validate: also check every file against these
#                                    No-Intro/Redump-style DAT(s) with igir, which hashes
#                                    INSIDE zips, CHDs and RVZs itself, so nothing is
#                                    extracted for this column. Adds "DAT": found (this file
#                                    satisfies a DAT entry by checksum), unused (NO entry
#                                    needs it -- its checksum matches nothing, OR another
#                                    file already filled that entry: igir keeps one copy per
#                                    game, so a duplicate reads as unused), or - (igir did
#                                    not report it). igir must be in PATH.
#   --output-format table|csv        for --validate: aligned columns (default), or RFC
#                                    4180 CSV -- every field quoted, inner quotes doubled
#   --decompress                     the REVERSE flow: every .chd / .rvz found becomes
#                                    its cue+bin (CD), gdi+tracks (GD-ROM) or .iso (DVD,
#                                    GameCube/Wii) again, and every .zip its ROM,
#                                    verified before extraction, and the compressed file
#                                    is deleted afterwards. Honours --keep, --dry-run,
#                                    --recursive, --flatten and --path FILE exactly as
#                                    the forward flow does.
#   -p DIR, --path DIR, --path=DIR   directory holding the games (default: current dir)
#   -p FILE, --path FILE             ONE game: that file only, in its own directory. A
#                                    loose image named this way is still converted
#                                    through the sheet beside it that references it.
#                                    --recursive and --flatten are ignored with a warning
#   -r, --recursive   also convert games found in subdirectories (hidden dirs are not
#                     entered, symlinks are not followed); each output is written next to
#                     its source, so the folder layout is preserved
#   --flatten         (alias --unnest; requires --recursive) write every output directly
#                     into the top directory instead, then remove the subdirectories
#                     that became empty (rmdir only: a folder that still holds anything
#                     is left alone). Two sources lifting to ONE name: if the arriving
#                     source is byte-identical to the one that made the existing output
#                     (proven by a sidecar written under --flatten, never guessed) it is
#                     a duplicate and is removed; otherwise the output is written as
#                     "Stem (1).ext", "(2)", ... and companions follow. A rerun in the
#                     same directory still SKIPS as before.
#   --emulator NAME   optional compatibility hint: nethersx2|aethersx2 force createcd for
#                     PS2 (those builds cannot read createdvd CHDs); pcsx2, lrps2, dolphin,
#                     duckstation, beetle-psx, pcsx-rearmed, swanstation, mednafen,
#                     beetle-saturn, kronos, yabause, flycast, redream change nothing
#   --m3u             (ps1/ps2/saturn/dreamcast) after converting, group multi-disc sets: every output whose
#                     name carries a disc token — "(Disc 2)", "(Disk 2)", "(CD 2)", "(DVD 2)",
#                     "(Disc 2 of 3)", also a letter — is moved into a folder named after
#                     the game (the name before the token) together with its siblings and
#                     .sbi sidecars, and "<game>/<game>.m3u" lists the discs in order. This
#                     also gathers discs converted by earlier runs, is idempotent, and only
#                     ever renames files within their directory; nothing is deleted.
#                     Dolphin does not read playlists and a cartridge has no discs, so this is
#                     refused for those consoles, and under auto it skips them.
#   -n  list what would be done (classification, space estimate); change nothing
#   -k  keep sources after a successful conversion
#
# Files the script creates inside the games directory:
#   <name>.chd.part / .rvz.part   in-progress output (renamed only when verified)
#   .compressman-work/            scratch for extracted archives; removed when done
#   .<name>.generated.cue         temporary cue next to a loose raw-CD image (ps2 only)
#   compressman.log               persistent run log (appended); .compressman.lock (empty)
#
# Environment overrides:
#   ps1/ps2: CHD_CODEC_DVD (default zstd; lzma,zlib,huff,flac is ~2-3% smaller but slower to
#        decode), CHD_CODEC_CD (default cdzs,cdfl; cdlz,cdzl,cdfl is the classic set),
#        CHD_NP (processors), CHD_FORCE_CD=1 (createcd for everything),
#        CHD_SKIP_SIZECHECK=1 (skip step 3; only for exotic multi-track cues)
#   wii: RVZ_CODEC (default zstd), RVZ_LEVEL (22), RVZ_BLOCK (131072 = 128 KiB, the size
#        Dolphin recommends; up to 2097152), WII_SKIP_HASHCHECK=1 (skip step 3),
#        WII_ALLOW_PROBLEMS=1 (accept a High-severity verify verdict; default refuses, and
#        under --decompress too),
#        WII_WBFS_TOOL=wit|internal (how a WBFS is turned into a plain ISO first; default:
#        wit when installed, else the built-in rebuild), WII_STRICT_EXIT=1 (treat a
#        dolphin-tool that dies by signal after writing its output as a failure; by default
#        such output is accepted only if verify and the SHA-1 cross-check pass, because
#        dolphin-tool from Dolphin 2603-2606 crashes at exit after a complete write)
#   both: KEEP=1 (same as -k)
#
# Requires: bash >= 4.3, GNU coreutils, util-linux flock, findutils. Per console:
#   ps1/ps2/saturn/dreamcast: chdman from MAME >= 0.262. wii: dolphin-tool (Dolphin >= 5.0-15xxx); wit
#        (Wiimms ISO Tools) is optional but recommended for .wbfs sources.
#   Per archive kind (only if such files are present): unzip (Info-ZIP, zip64-capable),
#   7zz/7z/7za, unrar (multi-volume RAR sets are refused), gzip, xz, tar. Linux only. Works on exFAT/NTFS drives (no symlinks used).
# Not covered: companion-only files without their sheet or main image (.sub, .mdf, .raw,
# .wbf1…) are ignored silently; hidden files and directories are ignored; subdirectories are only entered
# with --recursive; the converters have no timeout (a 4-8 GB image legitimately takes
# minutes); outputs are named after the image file, not its folder; the free-space check
# measures the top directory, not a subdirectory that is a separate mount.

set -euo pipefail
shopt -s inherit_errexit nullglob nocaseglob
IFS=$' \t\n'
# The script's own parsing (sort, od, df, listings) needs a stable locale, but
# the converters run under the caller's: some dolphin-tool builds crash at exit,
# after writing a complete file, when LC_ALL=C is set. See run_tool.
if [[ -v LC_ALL ]]; then
  ORIG_LC_ALL=$LC_ALL
  ORIG_LC_ALL_SET=1
else
  ORIG_LC_ALL=''
  ORIG_LC_ALL_SET=0
fi
readonly ORIG_LC_ALL ORIG_LC_ALL_SET
export LC_ALL=C
umask 022

readonly SCRIPT_NAME=${0##*/}
readonly VERSION=2.8
SCRIPT_PATH=${BASH_SOURCE[0]}

# ---------------------------------------------------------------- configuration
# --emulator: accepted names per console. Only nethersx2/aethersx2 change
# behaviour (ps2_preflight).
declare -A EMULATORS=(
  [ps1]="duckstation beetle-psx beetle pcsx-rearmed swanstation mednafen"
  [ps2]="pcsx2 lrps2 nethersx2 aethersx2"
  [saturn]="beetle-saturn beetle mednafen kronos yabause yaba-sanshiro"
  [dreamcast]="flycast redream"
  [wii]="dolphin"
  [gamecube]="dolphin"
  [megacd]="genesis-plus-gx picodrive"
  [psp]="ppsspp"
  [gb]="mgba gambatte sameboy"
  [gba]="mgba vba-next vbam"
  [atari7800]="prosystem"
  [atari800]="atari800"
  [atari2600]="stella stella2014"
  [atari5200]="atari800 a5200"
  [n64]="mupen64plus parallel-n64"
  [nds]="melonds desmume"
  [3ds]="citra azahar"
)
CONSOLE=''  # --console (required)
EMULATOR='' # --emulator (optional hint)
DRY_RUN=0
MODE="compress"     # compress | decompress | validate; main() dispatches on it
OUTPUT_FORMAT=table # --validate report: table | csv
DAT_PATH=''         # --dat-path: a DAT file or a directory of them; adds igir's verdict to --validate
TARGET_DIR=.        # --path; the script chdirs there before doing anything
SINGLE_FILE=''      # --path FILE: its basename; the candidate list is then that one entry
RECURSIVE=0         # --recursive
FLATTEN=0           # --flatten / --unnest (needs --recursive)
M3U=0               # --m3u (CD-based consoles)
KEEP=${KEEP:-${CHD_KEEP:-0}}

# ps2
CODEC_DVD=${CHD_CODEC_DVD:-zstd}
CODEC_CD=${CHD_CODEC_CD:-cdzs,cdfl}
NP=${CHD_NP:-}
FORCE_CD=${CHD_FORCE_CD:-0}
SKIP_SIZECHECK=${CHD_SKIP_SIZECHECK:-0}
# wii
RVZ_CODEC=${RVZ_CODEC:-zstd}
RVZ_LEVEL=${RVZ_LEVEL:-22}
RVZ_BLOCK=${RVZ_BLOCK:-131072}
SKIP_HASHCHECK=${WII_SKIP_HASHCHECK:-0}
ALLOW_PROBLEMS=${WII_ALLOW_PROBLEMS:-0}
WBFS_TOOL=${WII_WBFS_TOOL:-} # wit | internal; resolved in wii_preflight
STRICT_EXIT=${WII_STRICT_EXIT:-0}

readonly WII_DISC_SIZE=$((143432 * 2 * 32768)) # the disc size Dolphin presents for a WBFS (dual layer)
WORK=./.compressman-work                       # scratch, same filesystem as the games (never /tmp)
readonly LOG_NAME=compressman.log              # the one name, so scans can skip nested logs even when LOGFILE is /dev/null
LOGFILE=./$LOG_NAME
LOCK=./.compressman.lock # empty hidden file, left in place (see cleanup)

# ---------------------------------------------------------------- state
declare -a OK_ITEMS=() FAILED_ITEMS=() SKIPPED_ITEMS=() KEPT_ITEMS=() DUP_ITEMS=()
declare -a SRCSET=() # source_set_of: the item plus the files its profile says it owns
declare -a M3U_FILES=()
M3U_OK=0 # set by the profile: does this console's emulator family use .m3u playlists?
M3U_ERRORS=0
declare -a DRY_OUTS=() # dry-run: outputs the run would produce, so --m3u can predict the sets
declare -A PLANNED=()  # dry-run: the same outputs -> the item that would make each
declare -A OWNER=()    # image or track file -> the sheet it belongs to (claim_tracks)
declare -A SHARED=()   # a file two sheets reference -> the other sheets, one per line
DELETING=0             # an item's sources are being deleted (see on_signal)
AUTO=0                 # inside --console auto
CUR_PART=              # in-progress output (removed on abort)
CUR_WORK=              # in-progress per-item work dir (removed on abort)
CUR_TMPCUE=            # generated cue placed next to a loose image (removed on abort)
START_TS=$(date +%s)
TOOL_VERSION=''
MAX_NEED=0                                                         # dry-run: largest single-item peak space need
SCAN_ERRORS=0                                                      # --recursive: subdirectories that could not be read
OUT_EXT=''                                                         # set by the profile: chd | rvz
SEVENZIP=''                                                        # 7zz | 7z | 7za, resolved when needed
declare -a ITEM_EXTS=() SHEET_EXTS=() KEPT_EXTS=() SIDECAR_EXTS=() # set by the profile (see profiles)

# ---------------------------------------------------------------- logging
_ts() { date '+%Y-%m-%d %H:%M:%S'; }
LOG_BROKEN=0
_tolog() { # never fatal (the console still gets every line), but never silent either
  printf '%s\n' "$1" >> "$LOGFILE" 2> /dev/null && return 0
  ((LOG_BROKEN)) || {
    LOG_BROKEN=1
    printf '[%s] WARNING: cannot write to %s — continuing with console output only\n' "$(_ts)" "$LOGFILE" >&2
  }
  return 0
}
log() {
  local m
  m="[$(_ts)] $*"
  printf '%s\n' "$m"
  _tolog "$m"
}
warn() {
  local m
  m="[$(_ts)] WARNING: $*"
  printf '%s\n' "$m" >&2
  _tolog "$m"
}
err() {
  local m
  m="[$(_ts)] ERROR: $*"
  printf '%s\n' "$m" >&2
  _tolog "$m"
}
blank() { # visual separator between items (console and run log)
  printf '\n'
  _tolog ''
}
die() {
  err "$*"
  exit 2
}

# The header comment block is the help text. It is found by shape, not by line
# number, because writeShellApplication puts its own shebang and `set -o` lines
# before this file's text.
usage() {
  awk '
        /^#!/ { next }
        /^#/  { found = 1; sub(/^# ?/, ""); print; next }
        found { exit }
    ' "$SCRIPT_PATH"
  exit 0
}

# ---------------------------------------------------------------- cleanup / signals
# Remove whatever the in-progress item has created so far. Idempotent; never
# touches a source file. Shared by the signal trap and every failure path.
cleanup_partial() {
  if [[ -n $CUR_PART ]]; then
    rm -f -- "$CUR_PART"
    CUR_PART=
  fi
  if [[ -n $CUR_WORK && -d $CUR_WORK ]]; then
    rm -rf -- "${CUR_WORK:?}"
    CUR_WORK=
  fi
  if [[ -n $CUR_TMPCUE ]]; then
    rm -f -- "$CUR_TMPCUE"
    CUR_TMPCUE=
  fi
  return 0
}
cleanup() {
  cleanup_partial
  rmdir -- "$WORK" 2> /dev/null || : # only if empty
  # $LOCK stays: unlinking a lock file that another instance may already have
  # opened would let two runs proceed.
}
on_signal() {
  local sig=$1 code=$2
  trap - EXIT INT TERM HUP
  if ((DELETING)); then
    err "interrupted by SIG$sig while deleting the sources of a verified output; some of them may be gone"
  else
    err "interrupted by SIG$sig — cleaning up partial output; sources are untouched"
  fi
  cleanup
  exit "$code"
}
trap cleanup EXIT
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM
trap 'on_signal HUP 129' HUP

# ---------------------------------------------------------------- helpers
file_size() { stat -L -c %s -- "$1"; }
bytes_free() { df --output=avail -B1 -- . | tail -n 1 | tr -d ' '; }
human() { numfmt --to=iec-i --suffix=B -- "$1" 2> /dev/null || printf '%s B' "$1"; }
lc() { printf '%s' "${1,,}"; }
ext_of() {
  local b=${1##*/}
  [[ $b == *.* ]] && lc "${b##*.}" || printf ''
}
stem_of() {
  local b=${1##*/}
  printf '%s' "${b%.*}"
}
# A stem names "<stem>.<ext>" and the scratch dir "$WORK/<stem>", so it is never
# "", "." or ".." (rm -rf on those would be catastrophic).
usable_stem() { [[ -n $1 && $1 != . && $1 != .. && $1 != */* ]]; }
in_list() { # $1 needle, $@ haystack
  local n=$1 x
  shift
  for x in "$@"; do [[ $x == "$n" ]] && return 0; done
  return 1
}
# -v, or od collapses runs of identical 16-byte lines into a lone "*".
hex_at() { od -An -v -tx1 -j "$2" -N "$3" -- "$1" 2> /dev/null | tr -d ' \n'; }

# Where the output for source $1 goes: next to the source, or the top directory when flattening.
out_dir_for() {
  if ((FLATTEN)); then printf '.'; else dirname -- "$1"; fi
}

# After a nested source was deleted under --flatten: remove its directory and
# any ancestors that are now empty, never the top directory. rmdir refuses
# non-empty directories.
prune_empty_dirs() {
  local d=$1
  ((FLATTEN)) || return 0
  while [[ $d != . && $d != ./ && $d == ./* ]]; do
    rmdir -- "$d" 2> /dev/null || return 0
    log "  removed empty directory: ${d#./}"
    d=$(dirname -- "$d")
  done
  return 0
}

# Run an external converter/verifier with the caller's original locale, for
# output capture ($(...)). Logged runs use run_logged, which applies the same
# locale.
run_tool() {
  if ((ORIG_LC_ALL_SET)); then LC_ALL=$ORIG_LC_ALL "$@"; else env -u LC_ALL "$@"; fi
}

# Run an external command with the caller's locale, teeing its output to a
# per-item log; return its exit status. On a TTY the user also sees the live
# progress. The redirections belong to the external command, never to a shell
# function: a signal trap that fires while waiting must keep the script's own
# stdout/stderr.
run_logged() {
  local logf=$1
  shift
  local rc=0
  local -a cmd
  if ((ORIG_LC_ALL_SET)); then cmd=(env LC_ALL="$ORIG_LC_ALL" "$@"); else cmd=(env -u LC_ALL "$@"); fi
  printf '$ %s\n' "$*" >> "$logf"
  if [[ -t 1 ]]; then
    "${cmd[@]}" 2>&1 < /dev/null | tee -a -- "$logf" || rc=$?
    # end the line only if the tool left it open: a blank line is reserved for
    # separating items
    [[ -n $(tail -c1 -- "$logf" 2> /dev/null) ]] && printf '\n'
  else
    "${cmd[@]}" >> "$logf" 2>&1 < /dev/null || rc=$?
  fi
  return "$rc"
}

show_log_tail() { # print the last lines of a tool log, progress \r's collapsed
  [[ -s $1 ]] || return 0
  err "last lines of $1:"
  tr '\r' '\n' < "$1" | grep -v '^[[:space:]]*$' | tail -n 6 | sed 's/^/    | /' >&2
}

keep_failure_log() { # $1 log file, $2 tool name, $3 item desc: append collapsed output to the run log
  [[ -s $1 ]] || return 0
  {
    printf -- '----- %s output for %s (last 40 lines) -----\n' "$2" "$3"
    tr '\r' '\n' < "$1" | grep -v '^[[:space:]]*$' | tail -n 40
    printf -- '----- end -----\n'
  } >> "$LOGFILE" 2> /dev/null || :
  return 0
}

need_space() { # $1 bytes needed, $2 desc
  local free
  free=$(bytes_free) || {
    err "could not determine free space"
    return 1
  }
  [[ $free =~ ^[0-9]+$ ]] || {
    err "unparseable free space: $free"
    return 1
  }
  if ((free < $1)); then
    err "not enough free space for $2: need ~$(human "$1"), have $(human "$free")"
    return 1
  fi
  return 0
}

item_workdir() { # $1 stem -> prints a fresh, empty work dir
  local d=$WORK/$1
  rm -rf -- "${d:?}" && mkdir -p -- "$d" && printf '%s' "$d"
}

# Called on every item failure: keep the tool output for the run log, then
# discard the partial artifacts. Always returns 1, so the idiom is:
#     some_step || abandon_item "$DESC" || return 1
abandon_item() { # $1 item desc
  if [[ -n $CUR_WORK && -s $CUR_WORK/.tool.log ]]; then
    keep_failure_log "$CUR_WORK/.tool.log" converter "$1"
  fi
  cleanup_partial
  return 1
}

# Stops at the first file that cannot be deleted: the sheet comes last, and it
# must outlive its tracks.
remove_sources() { # $@ = files to delete; all must succeed
  local f s rc=0 sheet=${*: -1}
  ((KEEP)) && {
    log "  keeping sources$( ((UNCOUNTED)) || printf ' (--keep)')"
    return 0
  }
  DELETING=1
  for f in "$@"; do
    while IFS= read -r s; do
      [[ -n $s && $s != "$sheet" && -f $s ]] || continue
      log "  kept: ${f#./}, also referenced by ${s#./}"
      continue 2
    done <<< "${OWNER[$f]:-}${SHARED[$f]:-}"
    if rm -f -- "$f"; then log "  deleted: ${f#./}"; else
      err "could not delete source ${f#./}"
      rc=1
      break
    fi
  done
  DELETING=0
  return "$rc"
}

# ---------------------------------------------------------------- archive layer
# All listing is strict: an archive may hold only image files (and a sheet), no
# directories. Anything else is refused, so that deleting the archive cannot
# lose data.

archive_kind() { # $1 path -> zip|7z|rar|gz|xz|tar|'' (by extension, lower-cased)
  local b
  b=$(lc "${1##*/}")
  case $b in
    *.tar.gz | *.tgz | *.tar.xz | *.txz | *.tar) printf tar ;;
    *.zip) printf zip ;;
    *.7z) printf 7z ;;
    *.rar) printf rar ;;
    *.gz) printf gz ;;
    *.xz) printf xz ;;
    *) printf '' ;;
  esac
}
is_archive() { [[ -n $(archive_kind "$1") ]]; }

# The name the single member of a gz/xz stream gets: the archive name without its suffix.
stream_member() {
  local b=${1##*/}
  b=${b%.[gG][zZ]}
  b=${b%.[xX][zZ]}
  printf '%s' "$b"
}

# The output stem for an archive: strip the archive suffix, then one image extension
# if there is one ("Game.iso.gz" -> "Game", "Game (USA).zip" -> "Game (USA)").
archive_stem() {
  local b=${1##*/} l
  l=$(lc "$b")
  case $l in
    *.tar.gz) b=${b:0:${#b}-7} ;;
    *.tar.xz) b=${b:0:${#b}-7} ;;
    *.tgz | *.txz | *.zip | *.tar | *.rar) b=${b:0:${#b}-4} ;;
    *.7z | *.gz | *.xz) b=${b:0:${#b}-3} ;;
  esac
  if in_list "$(ext_of "$b")" "${ITEM_EXTS[@]}" "${SHEET_EXTS[@]}"; then b=$(stem_of "$b"); fi
  printf '%s' "$b"
}

sevenzip() { # resolve the 7-Zip binary once
  [[ -n $SEVENZIP ]] && return 0
  local t
  for t in 7zz 7z 7za; do
    if command -v "$t" > /dev/null 2>&1; then
      SEVENZIP=$t
      return 0
    fi
  done
  return 1
}

# unzip takes the archive's own name for a pattern where it has a * ? or [, and
# reads whichever file matches first: `Game [b1].zip` is also `Game b.zip`. Each
# becomes a class of itself. Only the last component is a pattern.
zip_name() { # $1 path
  local p=$1 b
  if [[ $p == *[*?[]* ]]; then
    b=${p##*/}
    p=${p:0:${#p}-${#b}}
    b=${b//\\/\\\\}
    b=${b//\[/\[\[\]}
    b=${b//\*/\[\*\]}
    b=${b//\?/\[\?\]}
    p+=$b
  fi
  printf '%s' "$p"
}

archive_tool_check() { # $1 kind -> die if the tool for it is missing
  case $1 in
    zip) command -v unzip > /dev/null 2>&1 || die "unzip is required for .zip archives" ;;
    7z) sevenzip || die "7zz/7z/7za is required for .7z archives" ;;
    rar) command -v unrar > /dev/null 2>&1 || die "unrar is required for .rar archives" ;;
    gz) command -v gzip > /dev/null 2>&1 || die "gzip is required for .gz archives" ;;
    xz) command -v xz > /dev/null 2>&1 || die "xz is required for .xz archives" ;;
    tar) command -v tar > /dev/null 2>&1 || die "tar is required for tar archives" ;;
  esac
}

# List members, one per line (directories are listed with a trailing "/").
archive_list() { # $1 path
  local kind
  kind=$(archive_kind "$1")
  case $kind in
    zip) unzip -Z1 "$(zip_name "$1")" < /dev/null ;;
    7z)
      # -slt: one block per entry; directories carry "Folder = +"
      "$SEVENZIP" l -spd -slt -ba -- "$1" < /dev/null | awk '
                /^Path = / { p = substr($0, 8) }
                /^Folder = \+/ { d = 1 }
                /^Attributes = D/ { d = 1 }
                /^$/ { if (p != "") print p (d ? "/" : ""); p = ""; d = 0 }
                END { if (p != "") print p (d ? "/" : "") }'
      ;;
    rar)
      # one block per entry with "Name:" and "Type:" lines. A header "Details:
      # RAR n, volume" marks a multi-volume set, which is refused: deleting this
      # one volume would break the set.
      local lt
      if [[ ${1##*/} == *[*?]* ]]; then
        printf 'unrar would take this name for a pattern; rename the file\n' >&2
        return 1
      fi
      lt=$(unrar lt -- "$1" < /dev/null) || return 1
      if grep -qE '^Details:.*volume' <<< "$lt"; then
        printf 'multi-volume RAR sets are not supported; extract by hand\n' >&2
        return 1
      fi
      printf '%s\n' "$lt" | awk '
                /^ *Name: / { sub(/^ *Name: /, ""); n = $0 }
                /^ *Type: / { t = $2; if (n != "") print n (t == "Directory" ? "/" : ""); n = "" }'
      ;;
    tar) tar -tf "$1" < /dev/null ;;
    gz | xz) stream_member "$1" ;;
    *) return 1 ;;
  esac
}

# Total uncompressed bytes (a conservative estimate for gz, whose size field wraps at 4 GiB).
archive_size() { # $1 path
  local kind n c
  kind=$(archive_kind "$1")
  case $kind in
    zip) unzip -Zt "$(zip_name "$1")" < /dev/null | sed -n 's/.*, \([0-9][0-9]*\) bytes uncompressed.*/\1/p' ;;
    7z) "$SEVENZIP" l -spd -slt -ba -- "$1" < /dev/null | awk -F' = ' '/^Size = /{s+=$2} END{printf "%.0f", s}' ;;
    rar) unrar lt -- "$1" < /dev/null | awk '/^ *Size: /{s+=$2} END{printf "%.0f", s}' ;;
    tar) tar -tvf "$1" < /dev/null | awk '{s+=$3} END{printf "%.0f", s}' ;;
    xz) xz -l --robot -- "$1" < /dev/null | awk -F'\t' '$1=="totals"{printf "%.0f", $5}' ;;
    gz)
      n=$(gzip -l -- "$1" < /dev/null | awk 'NR==2{print $2}')
      c=$(file_size "$1")
      # gzip stores the size modulo 2^32: below the compressed size it has
      # wrapped, so assume the largest PS2/Wii disc (8.5 GiB).
      if [[ ! $n =~ ^[0-9]+$ ]] || ((n < c)); then n=$((8 * 1024 * 1024 * 1024 + 512 * 1024 * 1024)); fi
      printf '%s' "$n"
      ;;
    *) return 1 ;;
  esac
}

# Extract all members flat into $2 (members were already checked to be flat).
archive_extract() { # $1 path, $2 dir, $3 log file
  local kind
  kind=$(archive_kind "$1")
  case $kind in
    zip) unzip -q -o -j "$(zip_name "$1")" -d "$2" > "$3" 2>&1 < /dev/null ;;
    7z) # into the current directory: a * in -o would be the archive's name
      local arc
      arc=$(realpath -- "$1") || return 1
      (CDPATH='' cd -- "$2" && "$SEVENZIP" e -spd -y -bd -bso0 -- "$arc") > "$3" 2>&1 < /dev/null
      ;;
    rar) unrar e -o+ -y -idq -- "$1" "$2/" > "$3" 2>&1 < /dev/null ;;
    tar) tar -xf "$1" -C "$2" --no-same-owner > "$3" 2>&1 < /dev/null ;;
    gz) gzip -dc -- "$1" > "$2/$(stream_member "$1")" 2> "$3" < /dev/null ;;
    xz) xz -dc -- "$1" > "$2/$(stream_member "$1")" 2> "$3" < /dev/null ;;
    *) return 1 ;;
  esac
}

# Escape a zip member name so unzip treats it literally, not as a wildcard pattern.
zip_escape() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\[/\\[}
  s=${s//\]/\\]}
  s=${s//\*/\\*}
  s=${s//\?/\\?}
  printf '%s' "$s"
}

# Peek at the first bytes of a member (classification only). The tools normally
# die of SIGPIPE once head has what it needs, so their exit code is ignored; the
# real run re-extracts with integrity checking.
archive_peek() { # $1 path, $2 member, $3 outfile, $4 uncompressed size, $5 bytes wanted
  local kind got
  kind=$(archive_kind "$1")
  case $kind in
    zip) unzip -p "$(zip_name "$1")" "$(zip_escape "$2")" 2> /dev/null < /dev/null | head -c "$5" > "$3" || : ;;
    7z) "$SEVENZIP" e -spd -so -bd -- "$1" "$2" 2> /dev/null < /dev/null | head -c "$5" > "$3" || : ;;
    rar) unrar p -inul -- "$1" "$2" 2> /dev/null < /dev/null | head -c "$5" > "$3" || : ;;
    tar) tar -xOf "$1" -- "$2" 2> /dev/null < /dev/null | head -c "$5" > "$3" || : ;;
    gz) gzip -dc -- "$1" 2> /dev/null < /dev/null | head -c "$5" > "$3" || : ;;
    xz) xz -dc -- "$1" 2> /dev/null < /dev/null | head -c "$5" > "$3" || : ;;
    *) return 1 ;;
  esac
  got=$(file_size "$3") || return 1
  ((got >= $5 || (got > 0 && got == $4)))
}

# ================================================================ profile: ps2 (chdman -> CHD)
# Detect the sector layout of a disc image from its bytes.
# Sets IMG_SECTOR (2048|2352) and IMG_TRACKTYPE (cue TRACK type). Returns 1 if unknown.
# $2 = "partial" when $1 is only the head of an image (skips the size-divisibility check).
IMG_SECTOR='' IMG_TRACKTYPE=''
detect_image() {
  local f=$1 partial=${2:-} size hdr mode pvd
  IMG_SECTOR='' IMG_TRACKTYPE=''
  size=$(file_size "$f") || return 1
  if [[ $partial == partial ]]; then size=0; fi # 0 is divisible by anything
  hdr=$(od -An -tx1 -N16 -- "$f" | tr -d ' \n') || return 1
  if [[ $hdr == 00ffffffffffffffffffff00* ]]; then # raw CD sector sync pattern
    mode=${hdr:30:2}
    local doff stride
    case $mode in 01) doff=16 ;; 02) doff=24 ;; *) return 1 ;; esac
    # The sector stride is confirmed by finding the PVD at sector 16. 2352 is a
    # plain raw image. 2448 is raw plus the 96-byte subcode, which chdman
    # extractraw yields for a CD CHD; it is accepted only in partial mode, for
    # identification, because the converter could not write a cue for it.
    for stride in 2352 2448; do
      [[ $stride == 2448 && $partial != partial ]] && break
      pvd=$(od -An -c -j $((16 * stride + doff + 1)) -N5 -- "$f" 2> /dev/null | tr -d ' ')
      if [[ $pvd == CD001 ]]; then
        ((size % stride == 0)) || return 1
        IMG_SECTOR=$stride IMG_TRACKTYPE="MODE${mode#0}/$stride"
        return 0
      fi
    done
    return 1
  fi
  pvd=$(od -An -c -j 32769 -N5 -- "$f" 2> /dev/null | tr -d ' ') || return 1
  if [[ $pvd == CD001 ]]; then
    ((size % 2048 == 0)) || return 1
    IMG_SECTOR=2048
    IMG_TRACKTYPE=MODE1/2048
    return 0
  fi
  return 1
}

# Write a single-track cue for image basename $2 (in the same dir as the cue $1).
write_cue() {
  local cue=$1 img=$2 type=$3
  [[ $img != *\"* ]] || {
    err "image name contains a double quote; cannot write a cue: $img"
    return 1
  }
  printf 'FILE "%s" BINARY\n  TRACK 01 %s\n    INDEX 01 00:00:00\n' "$img" "$type" > "$cue"
}

# Sheet grammar shared by the strict parsers and the lenient reference listers.
# The listers must find every reference the parsers do, or a broken sheet could
# leave its tracks unowned.
readonly RE_CUE_FILE_Q='^[[:space:]]*FILE[[:space:]]+"([^"]+)"'
readonly RE_CUE_FILE_U='^[[:space:]]*FILE[[:space:]]+([^[:space:]"]+)'
readonly RE_CUE_KEYWORD='^[[:space:]]*([Ff][Ii][Ll][Ee]|[Tt][Rr][Aa][Cc][Kk]|[Ii][Nn][Dd][Ee][Xx]|[Pp][Rr][Ee][Gg][Aa][Pp]|[Pp][Oo][Ss][Tt][Gg][Aa][Pp])[[:space:]]'
readonly RE_CUE_ANY_TRACK='^[[:space:]]*TRACK[[:space:]]+"?0*[1-9]'
readonly RE_CUE_TRACK='^[[:space:]]*TRACK[[:space:]]+[0-9]+[[:space:]]+([A-Z0-9/]+)'
# gdi track line: num lba type sectorsize filename [0]  -> groups: 1 sector size, 3 quoted name, 4 bare name
readonly RE_GDI_LINE='^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+([0-9]+)[[:space:]]+("([^"]+)"|([^[:space:]]+))'

# List the files a cue references (lenient: no validation, no output, keywords in
# any case, UTF-16 as far as its names are ASCII, since read drops the NULs).
# Sets CUE_FILES[].
declare -a CUE_FILES=()
cue_refs() {
  local line
  CUE_FILES=()
  shopt -s nocasematch
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line%$'\r'}
    line=${line#$'\xef\xbb\xbf'} # byte order marks: UTF-8, UTF-16
    line=${line#$'\xff\xfe'}
    line=${line#$'\xfe\xff'}
    if [[ $line =~ $RE_CUE_FILE_Q || $line =~ $RE_CUE_FILE_U ]]; then CUE_FILES+=("${BASH_REMATCH[1]}"); fi
  done < "$1" 2> /dev/null
  shopt -u nocasematch
}

# The file at path $2 from directory $1, each component by exact name or else
# ignoring case, as the sheets of a set often do. Sets SIBLING, spelled as find
# spells it; returns 1 when there is none.
SIBLING=''
find_sibling() {
  local rest=$2/ part f at=$1
  SIBLING=''
  while [[ -n $rest ]]; do
    part=${rest%%/*} rest=${rest#*/}
    case $part in
      '' | .) continue ;;
      ..)
        [[ $at == */* ]] || return 1 # above the tree
        at=${at%/*}
        continue
        ;;
    esac
    if [[ ! -e $at/$part ]]; then
      for f in "$at/$part"*; do # nocaseglob
        [[ ${f,,} == "${at,,}/${part,,}" ]] && {
          part=${f##*/}
          break
        }
      done
    fi
    at+=/$part
    [[ -e $at ]] || return 1
  done
  [[ -f $at ]] || return 1
  SIBLING=$at
}

# What a sheet of any kind refers to, whatever the console: SHEET_REFS[] gets the
# files that exist, and SHEET_BROKEN is 1 when one is missing.
declare -a SHEET_REFS=()
SHEET_BROKEN=0
sheet_refs() { # $1 sheet
  local dir=${1%/*} base n
  local -a names=()
  base=$(stem_of "$1")
  SHEET_REFS=() SHEET_BROKEN=0
  case $(ext_of "$1") in
    cue)
      cue_refs "$1" || : # the status is that of the last line's match
      names=("${CUE_FILES[@]}")
      ;;
    gdi)
      gdi_refs "$1" || :
      names=("${CUE_FILES[@]}")
      ;;
    ccd) names=("$base.img" "$base.sub") ;;
    mds) names=("$base.mdf") ;;
  esac
  ((${#names[@]})) || SHEET_BROKEN=1
  for n in "${names[@]}"; do
    n=${n//\\//}
    if find_sibling "$dir" "$n" || find_sibling "$dir" "${n##*/}"; then
      SHEET_REFS+=("$SIBLING")
    elif [[ $n != *.sub ]]; then SHEET_BROKEN=1; fi
  done
  return 0
}

# Fill OWNER for every directory the candidates are in. An owned file is reached
# through its sheet only: converted alone, a set would lose its other tracks. A
# sheet with a missing reference cannot say what it owns, so it also claims the
# images that carry its name, alone or with a track's or a tag's suffix ("Game
# (Track 1)", not "Game 2"). An .mds claims no .iso that way: burning tools write
# one beside a whole image. A console that takes no sheets has whole images only: there a sheet over
# one .iso owns nothing.
claim_tracks() { # $@ = candidate files
  local f d s e rest whole=0
  local -A dirs=()
  local -a broken=()
  OWNER=() SHARED=()
  [[ $CONSOLE == auto ]] || ((${#SHEET_EXTS[@]})) || whole=1
  for f in "$@"; do dirs[${f%/*}]=1; done
  for d in "${!dirs[@]}"; do
    for e in cue gdi ccd mds; do
      for s in "$d"/*."$e"; do
        [[ -f $s ]] || continue
        sheet_refs "$s"
        ((whole && ${#SHEET_REFS[@]} == 1)) && [[ ${SHEET_REFS[0],,} == *.iso ]] && continue
        for f in "${SHEET_REFS[@]}"; do
          if [[ -z ${OWNER[$f]:-} ]]; then OWNER[$f]=$s; else SHARED[$f]+=$'\n'$s; fi
        done
        ((SHEET_BROKEN)) && broken+=("$s")
      done
    done
  done
  for s in "${broken[@]}"; do
    for f in "${s%.*}"*; do
      case $(ext_of "$f") in
        iso) ((whole)) || [[ ${s,,} == *.mds || ${s,,} == *.ccd ]] && continue ;;
        bin | img | raw | mdf) ;;
        *) continue ;;
      esac
      rest=${f%.*}
      rest=${rest:$((${#s} - 4))} # every sheet extension has three letters
      case ${rest,,} in '' | '('* | ' ('* | '['* | ' ['* | *track*) ;; *) continue ;; esac
      [[ -n ${OWNER[$f]:-} ]] || OWNER[$f]=$s
    done
  done
}

# An owned file is named in the log when its sheet will not account for it: the
# sheet is about to fail, or is one this console does not take.
note_owned() { # $1 file
  local s=${OWNER[$1]}
  sheet_refs "$s"
  if ((SHEET_BROKEN)); then
    log "left alone: ${1#./} may belong to ${s#./}, which references a missing file"
  elif ((! AUTO)) && ! in_list "$(ext_of "$s")" "${SHEET_EXTS[@]}"; then
    log "left alone: ${1#./} belongs to ${s#./}, which --console $CONSOLE does not take"
  fi
}

# Validate a cue for conversion. Sets CUE_FILES[] and CUE_EXPECTED_FRAMES (sum
# of size/sectorsize over its files, or "" when that is unknown). The declared
# sector layout is checked against the bytes, because chdman converts a raw 2352
# image described as MODE1/2048 into garbage.
CUE_EXPECTED_FRAMES=''
parse_cue() {
  local cue=$1 dir line frames=0 ss='' skip=0 sz i first_ss='' who tracks=0
  local -a secsz=()
  CUE_FILES=()
  CUE_EXPECTED_FRAMES=''
  dir=$(dirname -- "$cue")
  who=${cue##*/}
  # Bash drops zero bytes, and would see a sheet where chdman sees none and never ends.
  [[ $(tr -d '\0' < "$cue" | wc -c) == "$(file_size "$cue")" ]] || {
    err "$who has zero bytes: is it UTF-16? Save it as UTF-8, without a byte order mark"
    return 1
  }
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line%$'\r'}
    line=${line#$'\xef\xbb\xbf'}
    # A file, a track or a gap that chdman passes over would be deleted with the cue.
    if [[ $line =~ $RE_CUE_KEYWORD && ${BASH_REMATCH[1]} != "${BASH_REMATCH[1]^^}" ]]; then
      err "$who has '${BASH_REMATCH[1]}' not in capitals, which chdman passes over: write it so"
      return 1
    fi
    if [[ $line =~ $RE_CUE_ANY_TRACK ]]; then tracks=1; fi
    if [[ $line =~ $RE_CUE_FILE_Q || $line =~ $RE_CUE_FILE_U ]]; then
      if [[ ${BASH_REMATCH[1]} == */* || ${BASH_REMATCH[1]} == *\\* ]]; then
        err "$who references a path, not a bare filename: ${BASH_REMATCH[1]}"
        return 1
      fi
      CUE_FILES+=("${BASH_REMATCH[1]}")
      secsz+=('')
    elif [[ $line =~ $RE_CUE_TRACK ]]; then
      case ${BASH_REMATCH[1]} in
        MODE1/2048 | MODE2/2048) ss=2048 ;;
        MODE1/2352 | MODE2/2352 | AUDIO) ss=2352 ;;
        MODE2/2336) ss=2336 ;;
        *)
          skip=1
          continue
          ;;
      esac
      ((${#secsz[@]})) || {
        err "$who: TRACK before FILE"
        return 1
      }
      i=$((${#secsz[@]} - 1))
      [[ -n $first_ss ]] || first_ss=$ss
      if [[ -z ${secsz[i]} ]]; then secsz[i]=$ss; elif [[ ${secsz[i]} != "$ss" ]]; then skip=1; fi
    fi
  done < "$cue"
  ((${#CUE_FILES[@]})) || {
    err "$who has no FILE entries"
    return 1
  }
  ((tracks)) || {
    err "$who has no TRACK, on which chdman never ends"
    return 1
  }
  for i in "${!CUE_FILES[@]}"; do
    [[ -f $dir/${CUE_FILES[i]} ]] || {
      err "$who references a missing file: ${CUE_FILES[i]}"
      return 1
    }
    if ((! skip)) && [[ -n ${secsz[i]} ]]; then
      sz=$(file_size "$dir/${CUE_FILES[i]}") || return 1
      ((sz % secsz[i] == 0)) || {
        err "$who: size of ${CUE_FILES[i]} is not a multiple of ${secsz[i]} (cue/image mismatch?)"
        return 1
      }
      frames=$((frames + sz / secsz[i]))
    else
      skip=1
    fi
  done
  # layout cross-check on the first (data) file
  if detect_image "$dir/${CUE_FILES[0]}"; then
    if [[ -n $first_ss && $first_ss != "$IMG_SECTOR" ]]; then
      err "$who declares ${first_ss}-byte sectors but '${CUE_FILES[0]}' has ${IMG_SECTOR}-byte sectors — refusing (fix the cue, or delete it to let the script generate one)"
      return 1
    fi
  else
    warn "could not independently verify the sector layout of '${CUE_FILES[0]}'; trusting the cue"
  fi
  # PREGAP and POSTGAP lines need no allowance: chdman keeps those out of FRAMES
  ((skip)) || CUE_EXPECTED_FRAMES=$frames
  return 0
}

# Cross-check that the CHD covers exactly the source image.
# UNCOUNTED: there is nothing to check a CD against (the callers reset it).
UNCOUNTED=0
check_chd_size() { # $1 = chd, $2 = dvd|cd, $3 = expected bytes (dvd) or frames (cd, may be "")
  local chd=$1 kind=$2 expect=$3 info logical frames=0 n
  ((SKIP_SIZECHECK)) && {
    warn "size check skipped (CHD_SKIP_SIZECHECK=1)"
    return 0
  }
  info=$(run_tool chdman info -v -i "$chd" 2>&1) || {
    err "chdman info failed on $chd"
    return 1
  }
  if [[ $kind == dvd ]]; then
    logical=$(printf '%s\n' "$info" | sed -n 's/^Logical size:[[:space:]]*\([0-9,]*\) bytes.*/\1/p' | tr -d ',')
    [[ $logical =~ ^[0-9]+$ ]] || {
      err "could not read logical size from chdman info"
      return 1
    }
    [[ $logical == "$expect" ]] || {
      err "CHD logical size $logical != source size $expect"
      return 1
    }
  else
    if [[ -z $expect ]]; then
      UNCOUNTED=1
      return 0
    fi
    # chdman pads GD-ROM tracks so that the high-density area starts at LBA
    # 45000. That PAD is part of FRAMES but of no file, so it is subtracted
    # (older chdman: no PAD field).
    while read -r n; do frames=$((frames + n)); done < <(printf '%s\n' "$info" | grep -o 'FRAMES:[0-9]*' | cut -d: -f2)
    while read -r n; do frames=$((frames - n)); done < <(printf '%s\n' "$info" | grep -o 'PAD:[0-9]*' | cut -d: -f2)
    ((frames == 0 && expect > 0)) && [[ $info == *"Tag='CHCD'"* ]] && {
      warn "frame-count check skipped (the CHD has the track metadata of early MAME versions, which chdman info does not list)"
      return 0
    }
    ((frames > 0)) || {
      err "no track metadata found in CHD"
      return 1
    }
    ((frames == expect)) || {
      err "CHD frame count $frames != source frame count $expect"
      return 1
    }
  fi
  return 0
}

# Identify the platform of a CD image from its bytes: the system id in sector
# 0's data (Saturn, Dreamcast, Mega CD) or the ISO 9660 PVD system identifier
# ("PLAYSTATION" for PS1 and PS2, "PSP GAME"). Prints
# saturn|dreamcast|megacd|playstation|psp, or nothing.
cd_platform_of() { # $1 image (raw 2352 or 2048), $2 "partial" allowed
  local off0 offp sys pvd
  detect_image "$1" "${2:-}" 2> /dev/null || return 0
  if [[ $IMG_SECTOR != 2048 ]]; then
    if [[ $IMG_TRACKTYPE == MODE2/* ]]; then off0=24 offp=$((16 * IMG_SECTOR + 24 + 8)); else off0=16 offp=$((16 * IMG_SECTOR + 16 + 8)); fi
  else
    off0=0 offp=$((16 * 2048 + 8))
  fi
  sys=$(od -An -c -j "$off0" -N 15 -- "$1" 2> /dev/null | tr -d ' \n')
  case $sys in
    SEGASEGASATURN) printf saturn ;;
    SEGASEGAKATANA) printf dreamcast ;;
    # RetroAchievements' disc-identification page: "the first 16 bytes must be
    # SEGADISCSYSTEM" (the 16th is a space, dropped here).
    SEGADISCSYSTEM) printf megacd ;;
    *)
      pvd=$(od -An -c -j "$offp" -N 11 -- "$1" 2> /dev/null | tr -d ' \n')
      [[ $pvd == PLAYSTATION ]] && printf playstation
      # "PSP GAME", as read from a real UMD dump.
      [[ $pvd == PSPGAME* ]] && printf psp
      ;;
  esac
  return 0
}

# ---- ps2 profile interface
ps2_preflight() {
  command -v chdman > /dev/null 2>&1 || die "required tool not found in PATH: chdman"
  local u
  u=$(chdman 2>&1 || :) # no-arg chdman exits non-zero by design
  [[ $u == *createdvd* ]] || die "this chdman is too old: it has no 'createdvd' (need MAME >= 0.262)"
  u=${u%%$'\n'*} # first line only, without a pipe: a builtin feeding head can die of SIGPIPE
  TOOL_VERSION="chdman ${u##*manager }"
  FORCE_CD=${CHD_FORCE_CD:-0}                                 # ps1 sets it, and auto may run ps2 after ps1
  case $EMULATOR in nethersx2 | aethersx2) FORCE_CD=1 ;; esac # they cannot read createdvd CHDs
  ITEM_EXTS=(iso bin img)
  SHEET_EXTS=(cue ccd mds)
  COMP_EXTS=(sub mdf)
  KEPT_EXTS=()
  SIDECAR_EXTS=()
  OUT_EXT=chd
  M3U_OK=1
  PLATFORM_EXPECT=playstation
  CHDMAN_DVD_ARGS=() # a derived profile (psp) may add to this AFTER calling us
  PEEK_BYTES=40000   # enough for the ISO 9660 PVD at sector 16 (2352-byte sectors)
  log "=== chdman: codecs dvd=$CODEC_DVD cd=$CODEC_CD  np=${NP:-auto}  force_cd=$FORCE_CD"
}

# Classify a loose or extracted source. Sets KIND_LABEL (for the dry run) and ITEM_MODE.
#   kept      : a CloneCD or Alcohol set, which chdman cannot read. Converting its .img as a
#               bare image would fold the audio tracks into the data track and still pass
#               every byte-level check
#   dvd | cd  : image handled directly;   cue : sheet (validated, may set CUE_EXPECTED_FRAMES)
ps2_classify() { # $1 path, $2 "partial" when $1 is only a peeked head
  KIND_LABEL='' ITEM_MODE='' EXTRA_SPACE=0 KIND_PLATFORM=''
  case $(ext_of "$1") in
    ccd)
      KIND_LABEL='CloneCD set (.ccd/.img/.sub) — chdman cannot read it; convert to .cue/.bin first' ITEM_MODE=kept
      return 0
      ;;
    mds)
      KIND_LABEL='Alcohol 120% set (.mds/.mdf) — chdman cannot read it; convert to .cue/.bin first' ITEM_MODE=kept
      return 0
      ;;
  esac
  if [[ $(ext_of "$1") == cue ]]; then
    [[ ${2:-} == partial ]] && {
      KIND_LABEL='cd (cue)'
      ITEM_MODE=cue
      return 0
    }
    parse_cue "$1" || return 1
    KIND_LABEL='cd (cue)'
    ITEM_MODE=cue
    KIND_PLATFORM=$(cd_platform_of "$(dirname -- "$1")/${CUE_FILES[0]}")
    return 0
  fi
  detect_image "$1" "${2:-}" || return 1
  if [[ $IMG_SECTOR == 2352 || $FORCE_CD == 1 ]]; then
    KIND_LABEL=cd ITEM_MODE=cd
  else
    KIND_LABEL=dvd ITEM_MODE=dvd
  fi
  KIND_PLATFORM=$(cd_platform_of "$1" "${2:-}")
  return 0
}

# Files that belong to $1 and must be converted with it / deleted with it. Sets COMPANIONS[].
ps2_companions() { # $1 path (sheet or image)
  COMPANIONS=()
  case $(ext_of "$1") in
    ccd | mds)
      sheet_refs "$1"
      COMPANIONS=("${SHEET_REFS[@]}")
      return 0
      ;;
    cue) ;;
    *) return 0 ;;
  esac
  local d f
  d=$(dirname -- "$1")
  cue_refs "$1"
  for f in "${CUE_FILES[@]}"; do COMPANIONS+=("$d/$f"); done
  return 0
}

# Produce the converter input. Sets CONV_INPUT, CONV_MODE (dvd|cd), CONV_EXPECT.
# A generated cue goes into $2, the item's scratch dir, when the image was
# extracted, or next to a loose image (as a tracked hidden file), because chdman
# resolves a cue's FILE relative to the cue itself.
chdman_prepare() { # $1 item path, $2 work dir
  local item=$1 wdir=$2 cue sz
  CONV_INPUT='' CONV_MODE='' CONV_EXPECT=''
  if [[ $ITEM_MODE == cue ]]; then
    CONV_INPUT=$item CONV_MODE=cd CONV_EXPECT=$CUE_EXPECTED_FRAMES
    return 0
  fi
  sz=$(file_size "$item") || return 1
  if [[ $ITEM_MODE == dvd ]]; then
    CONV_INPUT=$item CONV_MODE=dvd CONV_EXPECT=$sz
    return 0
  fi
  if [[ $item == "$wdir"/* ]]; then
    cue=$wdir/$(stem_of "$item").generated.cue
  else
    cue=$(dirname -- "$item")/.$(stem_of "$item").generated.cue
    rm -f -- "$cue" # stale leftover from a killed run
    CUR_TMPCUE=$cue
  fi
  write_cue "$cue" "${item##*/}" "$IMG_TRACKTYPE" || return 1
  CONV_INPUT=$cue CONV_MODE=cd CONV_EXPECT=$((sz / IMG_SECTOR))
  return 0
}

chdman_convert() { # $1 input, $2 mode, $3 output (.part), $4 log
  local sub codec
  local -a cmd
  if [[ $2 == dvd ]]; then
    sub=createdvd codec=$CODEC_DVD
  else
    sub=createcd codec=$CODEC_CD
  fi
  cmd=(chdman "$sub" -c "$codec")
  # PSP sets -hs 2048, as PPSSPP's documentation requires ("createdvd is what
  # you want ... -hs 2048"); the other DVD profiles leave this empty.
  if [[ $sub == createdvd && ${#CHDMAN_DVD_ARGS[@]} -gt 0 ]]; then cmd+=("${CHDMAN_DVD_ARGS[@]}"); fi
  if [[ -n $NP ]]; then cmd+=(-np "$NP"); fi
  cmd+=(-i "$1" -o "$3")
  log "  converting ($2, codecs $codec)"
  run_logged "$4" "${cmd[@]}" || {
    err "chdman $sub failed"
    show_log_tail "$4"
    return 1
  }
}

chdman_verify() { # $1 output (.part)
  local vout
  if ! vout=$(run_tool chdman verify -i "$1" 2>&1); then
    err "chdman verify FAILED"
    printf '%s\n' "$vout" | tr '\r' '\n' | tail -n 4 | sed 's/^/    | /' >&2
    return 1
  fi
  [[ $vout == *"verification successful"* ]] || {
    err "chdman verify exited 0 but did not report success"
    return 1
  }
  return 0
}

chdman_crosscheck() { # $1 input, $2 mode, $3 expect, $4 output (.part)
  check_chd_size "$4" "$2" "$3"
}

# ── the reverse flow, chdman side ────────────────────────────────────────────
# chdman info names the kind by its metadata tag: CHT2 (or the older CHCD) for
# CD tracks, CHGD for GD-ROM tracks, 'DVD ' for a DVD. Anything else is not a
# disc CHD.
chdman_decompress_classify() { # $1 file -> prints cd|gdi|dvd, or fails
  [[ $(hex_at "$1" 0 8) == 4d436f6d70724844 ]] || return 1 # "MComprHD"
  # No early `exit` in an awk that reads a live pipe: chdman, still writing,
  # would die of SIGPIPE, and pipefail would report a failure, depending on
  # timing.
  chdman info -i "$1" 2> /dev/null | awk '
        !found && /Tag=.CHT2.|Tag=.CHCD./ { print "cd";  found=1 }
        !found && /Tag=.CHGD./           { print "gdi"; found=1 }
        !found && /Tag=.DVD /            { print "dvd"; found=1 }
        END { exit !found }'
}
chdman_decompress_primary() { # $1 file, $2 kind, $3 stem -> the file collisions and playlists key on
  case $2 in cd) printf '%s.cue' "$3" ;; gdi) printf '%s.gdi' "$3" ;; *) printf '%s.iso' "$3" ;; esac
}
chdman_decompress_size() { # $1 file -> the logical (uncompressed) size in bytes
  chdman info -i "$1" 2> /dev/null | awk -F': *' '!d && /^Logical size:/ { gsub(/[^0-9]/, "", $2); print $2; d=1 }'
}
chdman_decompress_verify() { run_tool chdman verify -i "$1"; }
# Extracts into the work dir under the final names, not to a .part: extractcd
# writes the bin's name into the cue's FILE line.
chdman_decompress() { # $1 file, $2 kind, $3 work dir, $4 stem -> DECOMP_OUTS
  case $2 in
    cd)
      run_tool chdman extractcd -i "$1" -o "$3/$4.cue" -ob "$3/$4.bin" || return 1
      DECOMP_OUTS=("$3/$4.cue" "$3/$4.bin")
      ;;
    gdi) # chdman names the tracks "<stem>01.bin", "<stem>02.raw", ...
      run_tool chdman extractcd -i "$1" -o "$3/$4.gdi" || return 1
      DECOMP_OUTS=("$3/$4.gdi" "$3/$4"[0-9][0-9].bin "$3/$4"[0-9][0-9].raw)
      ;;
    dvd)
      run_tool chdman extractdvd -i "$1" -o "$3/$4.iso" || return 1
      DECOMP_OUTS=("$3/$4.iso")
      ;;
    *) return 1 ;;
  esac
}
# verify ran first and the extract is chdman's own inverse, so this is a sanity
# bound, not a re-hash: a DVD image must be exactly the logical size; a CD or
# GD-ROM sheet must reference what was extracted, with the CHD's frame count.
chdman_decompress_crosscheck() { # $1 file, $2 kind, $3 work dir, $4 stem
  local want have info
  if [[ $2 != dvd ]]; then # a sheet has no place for subcode, and extractcd leaves it out
    info=$(chdman info -v -i "$1" 2> /dev/null) || return 1
    [[ $(grep -o 'SUBTYPE:[A-Z_]*' <<< "$info" | sort -u) =~ ^(SUBTYPE:NONE)?$ ]] || UNCOUNTED=1
  fi
  case $2 in
    dvd)
      want=$(chdman_decompress_size "$1")
      have=$(file_size "$3/$4.iso")
      [[ -n $want && $have == "$want" ]] || {
        err "$4.iso is $have bytes; the CHD says $want"
        return 1
      }
      ;;
    cd)
      grep -qF -- "FILE \"$4.bin\"" "$3/$4.cue" || {
        err "$4.cue does not reference $4.bin"
        return 1
      }
      parse_cue "$3/$4.cue" && check_chd_size "$1" cd "$CUE_EXPECTED_FRAMES" || return 1
      ;;
    gdi)
      parse_gdi "$3/$4.gdi" && check_chd_size "$1" cd "$CUE_EXPECTED_FRAMES" || return 1
      ((${#CUE_FILES[@]} + 1 == ${#DECOMP_OUTS[@]})) || {
        err "$4.gdi references ${#CUE_FILES[@]} track(s); $((${#DECOMP_OUTS[@]} - 1)) extracted"
        return 1
      }
      ;;
  esac
}

# ================================================================ profile: ps1 (chdman createcd -> CHD)
# Same mechanics as ps2 with CD forced (a data-only .iso becomes a MODE1/2048
# cue). .sbi LibCrypt sidecars travel with the CHD.
# ── Mega CD / Sega CD ────────────────────────────────────────────────────────
# The ps1 chain without .sbi. genesis-plus-gx (a Mega Drive core)
# reads CHD.
megacd_preflight() {
  ps1_preflight
  PLATFORM_EXPECT=megacd
  SIDECAR_EXTS=()
}

# ── PSP ───────────────────────────────────────────────────────────────────────
# A UMD image is a 2048-byte-sector ISO 9660 filesystem, so it is a DVD to
# chdman; PPSSPP reads the CHD directly.
psp_preflight() {
  ps2_preflight
  ITEM_EXTS=(iso)
  SHEET_EXTS=() COMP_EXTS=()
  PLATFORM_EXPECT=psp
  CHDMAN_DVD_ARGS=(-hs 2048)
}

ps1_preflight() {
  ps2_preflight
  FORCE_CD=1
  ITEM_EXTS=(bin img iso)
  KEPT_EXTS=(pbp ecm)
  SIDECAR_EXTS=(sbi)
  log "=== $CONSOLE: every disc goes through createcd (codecs $CODEC_CD)"
}
# The sidecar files in directory $1, all of them or only those of stem $2, in any
# case of the extension. Sets SIDECARS[].
declare -a SIDECARS=()
find_sidecars() {
  local e f
  SIDECARS=()
  for e in "${SIDECAR_EXTS[@]}"; do
    for f in "$1"/*."$e"; do
      [[ -f $f ]] || continue
      [[ -z ${2:-} || $(stem_of "$f") == "$2" ]] && SIDECARS+=("$f")
    done
  done
  return 0
}
# Sidecar files (e.g. .sbi) are never deleted and must end up next to the output with
# its stem. From a loose source they only move when --flatten changed the directory.
# From an archive all of them are copied out of the scratch dir, whatever their name,
# because the archive is deleted next; a different file already there fails the item.
# Under --keep nothing is moved.
place_sidecars() { # $1 source stem, $2 source dir (or scratch dir), $3 output dir, $4 output stem (default $1)
  # Two stems, because a --flatten collision renames the output to "Stem (n)"
  # while the source's sidecars keep the original name.
  local src dst dstem=${4:-$1} from_archive=0
  [[ $2 == "$WORK"/* ]] && from_archive=1
  if ((from_archive)); then find_sidecars "$2"; else find_sidecars "$2" "$1"; fi
  for src in "${SIDECARS[@]}"; do
    [[ $2 -ef $3 && $dstem == "$1" ]] && continue # in place already
    dst=$3/$dstem.$(ext_of "$src")
    if [[ -e $dst ]]; then
      [[ $(sha1_of_set "$src") == "$(sha1_of_set "$dst")" ]] && continue
      if ((from_archive)); then
        err "sidecar ${dst#./} already exists with different content than the archive's ${src##*/}"
        return 1
      fi
      warn "sidecar ${dst#./} already exists; leaving ${src#./} where it is"
      continue
    fi
    if ((from_archive)); then
      cp -p -- "$src" "$dst" || return 1
      log "  placed sidecar: ${dst#./}"
    elif ((KEEP)); then
      cp -p -- "$src" "$dst" || return 1
      log "  copied sidecar: ${dst#./}"
    else
      mv -- "$src" "$dst" || return 1
      log "  moved sidecar: ${dst#./}"
    fi
  done
  return 0
}

# ================================================================ profile: saturn (chdman createcd -> CHD)
# Plain CD discs (MODE1/2352 + audio): the ps1 mechanics without .sbi sidecars.
saturn_preflight() {
  ps1_preflight
  SIDECAR_EXTS=()
  PLATFORM_EXPECT=saturn
}

# ================================================================ profile: dreamcast (chdman createcd -> CHD)
# GD-ROM dumps come as .gdi + track files or as Redump .cue + bins whose "REM HIGH-DENSITY
# AREA" marker makes chdman lay the disc out with the high-density area at LBA 45000 (it
# pads track 2; see check_chd_size). A .cue without the marker is converted as a plain CD,
# which is right for MIL-CD selfboot discs and wrong for GD-ROM dumps, so it is warned.
dreamcast_preflight() {
  ps1_preflight
  ITEM_EXTS=(bin img iso)
  SHEET_EXTS=(gdi cue ccd mds)
  COMP_EXTS=(raw sub mdf)
  KEPT_EXTS=(cdi pbp ecm)
  SIDECAR_EXTS=()
  PLATFORM_EXPECT=dreamcast
}
# A .gdi sheet: "N" then one line per track "num lba type sectorsize filename 0".
# Sets CUE_FILES[] and CUE_EXPECTED_FRAMES like parse_cue (padding is chdman's business).
parse_gdi() { # $1 gdi
  local gdi=$1 dir who line n=0 frames=0 sz fname i
  local -a secsz=()
  CUE_FILES=() CUE_EXPECTED_FRAMES=''
  dir=$(dirname -- "$gdi") who=${gdi##*/}
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line%$'\r'}
    [[ $line =~ ^[[:space:]]*[0-9]+[[:space:]]*$ ]] && continue # the track count line
    [[ -n ${line//[[:space:]]/} ]] || continue
    [[ $line =~ $RE_GDI_LINE ]] || {
      err "$who: unparseable track line: $line"
      return 1
    }
    secsz+=("${BASH_REMATCH[1]}")
    fname=${BASH_REMATCH[3]:-${BASH_REMATCH[4]}}
    [[ $fname == */* || $fname == *\\* ]] && {
      err "$who references a path, not a bare filename: $fname"
      return 1
    }
    [[ -f $dir/$fname ]] || {
      err "$who references a missing file: $fname"
      return 1
    }
    CUE_FILES+=("$fname")
    sz=$(file_size "$dir/$fname") || return 1
    ((secsz[n] > 0 && sz % secsz[n] == 0)) || {
      err "$who: size of $fname is not a multiple of ${secsz[n]}"
      return 1
    }
    frames=$((frames + sz / secsz[n]))
    n=$((n + 1))
  done < "$gdi"
  ((n)) || {
    err "$who has no track lines"
    return 1
  }
  CUE_EXPECTED_FRAMES=$frames
  # layout cross-check on the first data track the bytes can identify, as for
  # cues
  for i in "${!CUE_FILES[@]}"; do
    detect_image "$dir/${CUE_FILES[i]}" || continue
    if [[ ${secsz[i]} != "$IMG_SECTOR" ]]; then
      err "$who declares ${secsz[i]}-byte sectors for '${CUE_FILES[i]}' but the file has ${IMG_SECTOR}-byte sectors — refusing"
      return 1
    fi
    return 0
  done
  warn "$who: could not independently verify the sector layout of its data tracks; trusting the sheet"
  return 0
}
# Lenient listing of the files a .gdi references (no validation): used for ownership, so
# that a broken sheet never lets its track files be treated as loose images.
gdi_refs() { # $1 gdi -> CUE_FILES[]
  local line
  CUE_FILES=()
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line%$'\r'}
    [[ $line =~ $RE_GDI_LINE ]] && CUE_FILES+=("${BASH_REMATCH[3]:-${BASH_REMATCH[4]}}")
  done < "$1" 2> /dev/null
}
dreamcast_classify() { # $1 path, $2 "partial"
  local e f
  e=$(ext_of "$1")
  case $e in
    cdi)
      KIND_LABEL='cdi (DiscJuggler) — chdman cannot convert it; flycast reads it natively' ITEM_MODE=kept EXTRA_SPACE=0 KIND_PLATFORM=''
      return 0
      ;;
    gdi)
      KIND_LABEL='gd-rom (gdi)' ITEM_MODE=cue EXTRA_SPACE=0 KIND_PLATFORM=''
      [[ ${2:-} == partial ]] && return 0
      parse_gdi "$1" || return 1
      for f in "${CUE_FILES[@]}"; do
        KIND_PLATFORM=$(cd_platform_of "$(dirname -- "$1")/$f")
        [[ -n $KIND_PLATFORM ]] && break
      done
      return 0
      ;;
    cue)
      ps2_classify "$@" || return 1
      [[ ${2:-} == partial ]] && return 0
      if grep -qi 'HIGH-DENSITY AREA' -- "$1"; then
        KIND_LABEL='gd-rom (redump cue)'
      else
        warn "${1#./}: no \"REM HIGH-DENSITY AREA\" marker — converted as a plain CD (right for MIL-CD, wrong for a GD-ROM dump)"
      fi
      if [[ -z $KIND_PLATFORM ]]; then
        for f in "${CUE_FILES[@]}"; do
          KIND_PLATFORM=$(cd_platform_of "$(dirname -- "$1")/$f")
          [[ -n $KIND_PLATFORM ]] && break
        done
      fi
      return 0
      ;;
  esac
  ps2_classify "$@"
}
dreamcast_companions() { # $1 path
  local d f
  if [[ $(ext_of "$1") == gdi ]]; then
    COMPANIONS=()
    d=$(dirname -- "$1")
    gdi_refs "$1"
    for f in "${CUE_FILES[@]}"; do COMPANIONS+=("$d/$f"); done
    return 0
  fi
  ps2_companions "$@"
}

# ================================================================ profile: wii (dolphin-tool -> RVZ)
wii_preflight() {
  command -v dolphin-tool > /dev/null 2>&1 || die "required tool not found in PATH: dolphin-tool"
  local u
  u=$(dolphin-tool 2>&1 || :)
  [[ $u == *convert* && $u == *verify* && $u == *header* ]] || die "this dolphin-tool does not offer convert/verify/header"
  TOOL_VERSION="dolphin-tool"
  PLATFORM_EXPECT=wii
  case $RVZ_CODEC in zstd | bzip2 | lzma | lzma2) ;; *) die "RVZ_CODEC must be zstd, bzip2, lzma or lzma2" ;; esac
  [[ $RVZ_LEVEL =~ ^[0-9]+$ && $RVZ_BLOCK =~ ^[0-9]+$ ]] || die "RVZ_LEVEL and RVZ_BLOCK must be integers"
  case $WBFS_TOOL in
    '') if command -v wit > /dev/null 2>&1; then WBFS_TOOL=wit; else WBFS_TOOL=internal; fi ;;
    wit) command -v wit > /dev/null 2>&1 || die "WII_WBFS_TOOL=wit but wit is not in PATH" ;;
    internal) ;;
    *) die "WII_WBFS_TOOL must be wit or internal" ;;
  esac
  ITEM_EXTS=(iso gcm wbfs gcz ciso wia)
  SHEET_EXTS=()
  COMP_EXTS=(wbf1 wbf2 wbf3 wbf4 wbf5 wbf6 wbf7 wbf8 wbf9)
  KEPT_EXTS=(wad)
  SIDECAR_EXTS=()
  OUT_EXT=rvz
  M3U_OK=0
  PEEK_BYTES=1024 # disc magic at 0x18/0x1C, NKit marker at 0x200
  log "=== wii: rvz codec=$RVZ_CODEC level=$RVZ_LEVEL block=$RVZ_BLOCK  wbfs via $WBFS_TOOL  strict_exit=$STRICT_EXIT"
}

# Recognise GC/Wii container formats from their bytes. KIND_LABEL is the format;
# ITEM_MODE is "disc" for anything dolphin-tool can convert, "kept" for what it cannot.
wii_classify() { # $1 path, $2 "partial" when $1 is only a peeked head
  local m0 gcm wim nk
  KIND_LABEL='' ITEM_MODE='' EXTRA_SPACE=0 KIND_PLATFORM=''

  m0=$(hex_at "$1" 0 4)
  gcm=$(hex_at "$1" 28 4)
  wim=$(hex_at "$1" 24 4)
  case $m0 in
    57424653) # "WBFS": rebuilt to a plain disc first (see dolphin_prepare)
      KIND_LABEL=wbfs
      # intermediate plain ISO: wit writes the single-layer size, the built-in rebuild
      # the dual-layer size Dolphin presents; both are sparse, this is the worst case
      if [[ $WBFS_TOOL == wit ]]; then EXTRA_SPACE=$((143432 * 32768)); else EXTRA_SPACE=$WII_DISC_SIZE; fi
      ;;
    01c00bb1) KIND_LABEL=gcz ;; # GCZ magic 0xB10BC001 (little-endian)
    4349534f)                   # "CISO": like WBFS, no exact size for dolphin-tool
      KIND_LABEL='ciso (dolphin-tool cannot convert it; wit copy --iso --raw first)' ITEM_MODE=kept
      return 0
      ;;
    57494101) KIND_LABEL=wia ;; # "WIA\1"
    52565a01)                   # "RVZ\1": already the target format
      KIND_LABEL='rvz (already compressed)' ITEM_MODE=kept
      return 0
      ;;
    *)
      if [[ $gcm == c2339f3d ]]; then
        KIND_LABEL=gamecube KIND_PLATFORM=gamecube
      elif [[ $wim == 5d1c9ea3 ]]; then
        KIND_LABEL=wii KIND_PLATFORM=wii
      else
        return 1
      fi
      nk=$(hex_at "$1" 512 4)
      if [[ $nk == 4e4b4954 ]]; then # "NKIT": lossy container, restore with NKit first
        err "${1#./}: NKit image — restore it to a full dump with NKit before converting"
        return 1
      fi
      ;;
  esac
  ITEM_MODE=disc
  return 0
}

# A split WBFS (Game.wbfs + Game.wbf1 + …) is one image: the parts are companions.
wii_companions() { # $1 path
  COMPANIONS=()
  [[ $(ext_of "$1") == wbfs ]] || return 0
  local base=${1%.*} i p missing=0
  for i in 1 2 3 4 5 6 7 8 9; do
    p=$base.wbf$i
    if [[ -f $p ]]; then
      ((missing)) && {
        err "${1#./}: split part wbf$i present but an earlier part is missing"
        return 1
      }
      COMPANIONS+=("$p")
    else
      missing=1
    fi
  done
  return 0
}

# dolphin-tool cannot convert WBFS to RVZ: its WBFS reader reports an inexact
# data size, on which the RVZ writer asserts. So the plain disc is rebuilt here
# from the cluster map, the way Dolphin's own reader (DiscIO/WbfsBlob.cpp)
# presents it:
#   * the disc is the dual-layer size, 143432*2 sectors of 32 KiB (9.4 GB);
#   * cluster i lives at wlba[i] * cluster_size in the concatenated split parts;
#   * an unmapped cluster (wlba 0) is read from offset 0 (the header area), not
#     as zeros. The final SHA-1 cross-check against Dolphin's reading of the
#     original WBFS depends on it.
wbfs_to_iso() { # $1 wbfs path, $2 out iso, $3.. split parts (in order)
  local wbfs=$1 out=$2 hd_s wb_s hd wb n_hd nblocks i w src len total=0
  local -a parts=("$wbfs" "${@:3}") sizes=() tbl=()
  shift 2
  WBFS_PARTS=("${parts[@]}")
  hd_s=$(hex_at "$wbfs" 8 1)
  wb_s=$(hex_at "$wbfs" 9 1)
  n_hd=$(hex_at "$wbfs" 4 4)
  [[ $hd_s =~ ^[0-9a-f]{2}$ && $wb_s =~ ^[0-9a-f]{2}$ && $n_hd =~ ^[0-9a-f]{8}$ ]] || {
    err "WBFS header is truncated"
    return 1
  }
  hd_s=$((16#$hd_s))
  wb_s=$((16#$wb_s))
  n_hd=$((16#$n_hd))
  ((hd_s >= 9 && hd_s <= 12 && wb_s >= 15 && wb_s <= 30)) || {
    err "WBFS header has implausible sector sizes (hd 2^$hd_s, wbfs 2^$wb_s)"
    return 1
  }
  hd=$((1 << hd_s))
  wb=$((1 << wb_s))
  for i in "${parts[@]}"; do
    len=$(file_size "$i") || return 1
    sizes+=("$len")
    total=$((total + len))
  done
  ((total == n_hd * hd)) || {
    err "WBFS size mismatch: header says $((n_hd * hd)) bytes, parts total $total (missing .wbfN part?)"
    return 1
  }
  nblocks=$(((WII_DISC_SIZE + wb - 1) / wb))
  ((sizes[0] >= hd + 256 + nblocks * 2)) || {
    err "WBFS first part too small to hold the cluster table"
    return 1
  }
  mapfile -t tbl < <(od -An --endian=big -tu2 -j $((hd + 256)) -N $((nblocks * 2)) -w2 -v -- "$wbfs" | tr -d ' ')
  ((${#tbl[@]} == nblocks)) || {
    err "could not read the WBFS cluster table"
    return 1
  }
  : > "$out" || return 1
  truncate -s "$WII_DISC_SIZE" -- "$out" || return 1
  for ((i = 0; i < nblocks; i++)); do
    w=${tbl[i]}
    [[ $w =~ ^[0-9]+$ ]] || {
      err "corrupt WBFS cluster table entry $i"
      return 1
    }
    src=$((w * wb))
    len=$wb
    ((i * wb + len > WII_DISC_SIZE)) && len=$((WII_DISC_SIZE - i * wb))
    wbfs_copy_range "$src" "$len" "$out" $((i * wb)) "${sizes[@]}" || return 1
  done
  return 0
}
# copy $2 bytes from global offset $1 of the concatenated parts to $3 at offset $4
wbfs_copy_range() {
  local src=$1 len=$2 out=$3 dst=$4 base=0 k=0 take
  shift 4
  local -a sizes=("$@")
  while ((len > 0)); do
    while ((k < ${#sizes[@]} && src >= base + sizes[k])); do
      base=$((base + sizes[k]))
      k=$((k + 1))
    done
    ((k < ${#sizes[@]})) || {
      err "WBFS cluster points beyond the end of the file"
      return 1
    }
    take=$((base + sizes[k] - src))
    ((take > len)) && take=$len
    dd if="${WBFS_PARTS[k]}" of="$out" bs=1M iflag=skip_bytes,count_bytes oflag=seek_bytes \
      skip="$((src - base))" count="$take" seek="$dst" conv=notrunc,sparse status=none < /dev/null || return 1
    src=$((src + take))
    dst=$((dst + take))
    len=$((len - take))
  done
  return 0
}
declare -a WBFS_PARTS=() # set by wbfs_to_iso for wbfs_copy_range

# CONV_EXPECT carries the path whose disc SHA-1 the RVZ must reproduce: the
# source itself, or for a WBFS the wit-made ISO (wit copy --raw is byte-exact),
# or the original WBFS when the built-in rebuild was used.
dolphin_prepare() { # $1 item path, $2 work dir
  CONV_INPUT=$1 CONV_MODE=disc CONV_EXPECT=$1
  [[ $KIND_LABEL == wbfs ]] || return 0
  local iso logf=$2/.wbfs.log hd used
  # The header sector is the disc table from its 13th byte, one a disc. An RVZ holds
  # one, so the others would go with the file.
  hd=$(hex_at "$1" 8 1)
  [[ $hd =~ ^(09|0a|0b|0c)$ ]] || {
    err "${1#./}: the WBFS header is damaged"
    return 1
  }
  used=$(hex_at "$1" 12 $(((1 << 16#$hd) - 12)) | fold -w2 | grep -cvx 00) || :
  ((used == 1)) || {
    err "${1#./} holds $used discs, not one: extract them with 'wit extract' or 'wwt extract'"
    return 1
  }
  iso=$2/$(stem_of "$1").plain.iso
  rm -f -- "$iso"
  if [[ $WBFS_TOOL == wit ]]; then
    log "  rebuilding plain disc from WBFS with wit (${#COMPANIONS[@]} split part(s))"
    run_logged "$logf" wit copy --iso --raw -q -- "$1" "$iso" || {
      err "wit copy failed"
      show_log_tail "$logf"
      return 1
    }
    [[ -s $iso ]] || {
      err "wit produced no ISO"
      return 1
    }
    CONV_INPUT=$iso CONV_EXPECT=$iso
  else
    log "  rebuilding plain disc from WBFS (built-in: $(human "$WII_DISC_SIZE") sparse, ${#COMPANIONS[@]} split part(s))"
    wbfs_to_iso "$1" "$iso" "${COMPANIONS[@]}" || return 1
    CONV_INPUT=$iso CONV_EXPECT=$1
  fi
  return 0
}

# Some dolphin-tool builds (Dolphin 2603-2606) crash at exit (SIGSEGV) after
# writing their output completely, depending on the environment. So when the
# output exists, a death by signal is only a warning: dolphin-tool's own verify
# and the SHA-1 cross-check decide. A clean non-zero exit remains a failure.
wii_tolerate_crash() { # $1 rc, $2 what, $3 evidence file/string (non-empty = output present)
  ((! STRICT_EXIT)) && ((${1} >= 128)) && [[ -n $3 ]] || return 1
  warn "dolphin-tool $2 died from signal $(($1 - 128)) after producing output; trusting only the verification that follows"
  return 0
}

dolphin_convert() { # $1 input, $2 mode, $3 output (.part), $4 log
  local udir rc=0
  udir=$(dirname -- "$4")/.dolphin-user # keep dolphin-tool's scratch inside ours
  log "  converting (rvz, $RVZ_CODEC level $RVZ_LEVEL, block $RVZ_BLOCK)"
  run_logged "$4" dolphin-tool convert -u "$udir" -i "$1" -o "$3" -f rvz -b "$RVZ_BLOCK" -c "$RVZ_CODEC" -l "$RVZ_LEVEL" || rc=$?
  ((rc == 0)) && return 0
  if [[ -s $3 ]] && wii_tolerate_crash "$rc" convert "$3"; then return 0; fi
  err "dolphin-tool convert failed (exit $rc)"
  show_log_tail "$4"
  return 1
}

# dolphin-tool verify prints hashes and a "Problems Found: No|Yes" verdict followed by
# "Severity: High|Medium|Low" blocks. Exit status alone is not enough (it is 0 either way).
dolphin_verify() { # $1 output (.part)
  local vout verdict high=0 s rc=0
  vout=$(run_tool dolphin-tool verify -i "$1" 2>&1) || rc=$?
  if ((rc != 0)) && ! { [[ $vout == *"Problems Found:"* ]] && wii_tolerate_crash "$rc" verify "$vout"; }; then
    err "dolphin-tool verify FAILED (exit $rc)"
    printf '%s\n' "$vout" | grep -v 'Segmentation fault' | tail -n 6 | sed 's/^/    | /' >&2
    return 1
  fi
  verdict=$(printf '%s\n' "$vout" | sed -n 's/^Problems Found: *//p')
  verdict=${verdict%%$'\n'*}
  case $verdict in
    No) return 0 ;;
    Yes)
      while IFS= read -r s; do [[ $s == High ]] && high=1; done < <(printf '%s\n' "$vout" | sed -n 's/^Severity: *//p')
      if ((high)) && ((! ALLOW_PROBLEMS)); then
        err "dolphin-tool verify reports a High-severity problem (set WII_ALLOW_PROBLEMS=1 to accept):"
        printf '%s\n' "$vout" | grep -E '^(Severity|Summary):' | sed 's/^/    | /' >&2
        return 1
      fi
      warn "dolphin-tool verify reports problems with the source dump (converted anyway; it is still lossless):"
      printf '%s\n' "$vout" | grep -E '^(Severity|Summary):' | sed 's/^/    | /' >&2
      return 0
      ;;
    *)
      err "dolphin-tool verify gave no 'Problems Found' verdict"
      return 1
      ;;
  esac
}

wii_sha1() { # prints the disc SHA-1 dolphin-tool computes for $1 (any format it reads)
  local out rc=0
  out=$(run_tool dolphin-tool verify -i "$1" -a sha1 2> /dev/null) || rc=$?
  out=$(printf '%s\n' "$out" | grep -oE '^[0-9a-f]{40}$' | tail -n 1 || :)
  ((rc == 0)) || wii_tolerate_crash "$rc" "verify -a sha1" "$out" || return 1
  [[ -n $out ]] || return 1
  printf '%s' "$out"
}

# ══ the zip toolchain ════════════════════════════════════════════════════════
# For cartridge systems the "compressed format" is a container the emulator
# never opens: RetroArch extracts a .zip in the frontend for every core that
# does not set block_extract, and the usual cores (mgba, stella,
# prosystem) all take one. The console profile supplies only the extensions and
# the identification.
#
# The archive holds one member under the ROM's own name, without extra
# attributes (-X) or a path (-j). It is not reproducible across runs, because
# zip stores the source's mtime; ROM DATs hash the member, and so does the
# cross-check.
zipper_preflight() {
  command -v zip > /dev/null 2>&1 || die "zip is required (--console $CONSOLE)"
  command -v unzip > /dev/null 2>&1 || die "unzip is required (--console $CONSOLE)"
  TOOL_VERSION="zip $(zip -v 2> /dev/null | sed -n 's/^This is Zip \([0-9.]*\).*/\1/p' | head -1)"
  SHEET_EXTS=() COMP_EXTS=() KEPT_EXTS=() SIDECAR_EXTS=()
  OUT_EXT=zip
  M3U_OK=0
  PEEK_BYTES=512
  KIND_LABEL='' ITEM_MODE='' EXTRA_SPACE=0 KIND_PLATFORM=''
}
# A cartridge has no companions, which is 0 with an empty list; 1 would mean
# "could not determine" and fail the item.
zipper_companions() {
  COMPANIONS=()
  return 0
}
zipper_prepare() { # $1 item, $2 work dir
  CONV_INPUT=$1 CONV_MODE=rom CONV_EXPECT=$(file_size "$1")
}
zipper_convert() { # $1 input, $2 mode, $3 output (.part), $4 log
  log "  packing ($KIND_LABEL, zip -9)" # the chdman/dolphin converts log their kind the same way
  run_tool zip -q -9 -X -j "$3" "$1" >> "$4" 2>&1
}
zipper_verify() { run_tool unzip -tqq "$(zip_name "$1")"; }
# The source's CRC-32, taken from gzip's trailer so that no new tool is needed
# (verified equal to zlib's crc32).
crc32_of() { gzip -1 -c -- "$1" | tail -c8 | od -An -tx4 -N4 | tr -d ' \n'; }
# The member row of `unzip -v`, found by its shape: the name is the last column
# and can contain spaces. Our archives hold one member, so the row whose first
# field is a size and seventh a CRC-32 is it.
zip_member_row() { unzip -v "$(zip_name "$1")" 2> /dev/null | awk '!d && $1 ~ /^[0-9]+$/ && $7 ~ /^[0-9a-fA-F]{8}$/ { print $1, tolower($7); d=1 }'; }
zipper_crosscheck() { # $1 input, $2 mode, $3 expect (bytes), $4 output (.part)
  local want have size
  want=$(crc32_of "$1")
  read -r size have < <(zip_member_row "$4")
  [[ $have == "$want" ]] || {
    err "CRC-32 mismatch: source $want, member $have"
    return 1
  }
  [[ $size == "$3" ]] || {
    err "member is $size bytes; source is $3"
    return 1
  }
}
# reverse: a single-member zip back to the ROM under the member's own name
zipper_decompress_classify() { # $1 file -> "rom", or fails
  [[ $(hex_at "$1" 0 4) == 504b0304 ]] || return 1
  (($(unzip -Z1 "$(zip_name "$1")" 2> /dev/null | grep -c .) == 1)) || return 1 # exactly one member
  printf rom
}
# The member keeps its own extension but takes the stem the caller resolved:
# under a --flatten collision the archived name is the file the collision was
# about.
zipper_decompress_primary() { # $1 file, $2 kind, $3 stem -> "<stem>.<member ext>"
  local m
  m=$(unzip -Z1 "$(zip_name "$1")" 2> /dev/null | head -n1)
  printf '%s.%s' "$3" "${m##*.}"
}
zipper_decompress_size() { unzip -l "$(zip_name "$1")" 2> /dev/null | awk 'END { print $1 }'; }
zipper_decompress_verify() { run_tool unzip -tqq "$(zip_name "$1")"; }
zipper_decompress() { # $1 file, $2 kind, $3 work dir, $4 stem -> DECOMP_OUTS
  local m want
  local -a got
  m=$(unzip -Z1 "$(zip_name "$1")" 2> /dev/null | head -n1) || return 1
  run_tool unzip -q -j "$(zip_name "$1")" -d "$3/member" || return 1
  # by what is there: the listing shows a name that is not ASCII with ? in it
  mapfile -d '' got < <(find "$3/member" -type f -print0)
  ((${#got[@]} == 1)) || return 1
  want=$3/$4.${m##*.}
  mv -n -- "${got[0]}" "$want" || return 1
  DECOMP_OUTS=("$want")
}
zipper_decompress_crosscheck() { # $1 file, $2 kind, $3 work dir, $4 stem
  local m want have
  m=$(unzip -Z1 "$(zip_name "$1")" | head -n1)
  want=$(zip_member_row "$1" | cut -d' ' -f2)
  have=$(crc32_of "$3/$4.${m##*.}")
  [[ $want == "$have" ]] || {
    err "extracted $m has CRC $have; the archive says $want"
    return 1
  }
}

# ── Game Boy / Game Boy Color ─────────────────────────────────────────────────
# Pan Docs, "The Cartridge Header": the boot ROM refuses a cartridge without the
# 48-byte Nintendo logo at $0104-$0133, and $0143 bit 7 marks a Color title.
readonly GB_LOGO=ceed6666cc0d000b03730083000c000d0008111f8889000edccc6ee6ddddd999bbbb67636e0eecccdddc999fbbb9333e
gb_preflight() {
  zipper_preflight
  ITEM_EXTS=(gb gbc)
  PLATFORM_EXPECT=gb
}
gb_classify() { # $1 file -> ITEM_MODE/KIND_LABEL/KIND_PLATFORM
  KIND_LABEL='' ITEM_MODE='' EXTRA_SPACE=0 KIND_PLATFORM=''
  [[ $(hex_at "$1" $((0x104)) 48) == "$GB_LOGO" ]] || return 1
  local cgb
  cgb=$(hex_at "$1" $((0x143)) 1)
  if ((0x${cgb:-0} & 0x80)); then KIND_LABEL='gbc rom'; else KIND_LABEL='gb rom'; fi
  KIND_PLATFORM=gb ITEM_MODE=rom
}

# ── Game Boy Advance ──────────────────────────────────────────────────────────
# The cartridge header, from devkitPro's gbafix.c, which writes these fields:
# the 156-byte Nintendo logo at 0x04-0x9F and the fixed value 0x96 at 0xB2. The
# BIOS refuses a cartridge without either.
readonly GBA_LOGO=24ffae51699aa2213d84820a84e409ad11248b98c0817f21a352be199309ce2010464a4af82731ec58c7e83382e3cebf85f4df94ce4b09c194568ac01372a7fc9f844d73a3ca9a615897a327fc039876231dc7610304ae56bf38840040a70efdff52fe036f9530f197fbc08560d68025a963be03014e38e2f9a234ffbb3e0344780090cb88113a9465c07c6387f03cafd625e48b380aac7221d4f807
gba_preflight() {
  zipper_preflight
  ITEM_EXTS=(gba)
  PLATFORM_EXPECT=gba
}
gba_classify() {
  KIND_LABEL='' ITEM_MODE='' EXTRA_SPACE=0 KIND_PLATFORM=''
  [[ $(hex_at "$1" 4 156) == "$GBA_LOGO" && $(hex_at "$1" $((0xB2)) 1) == 96 ]] || return 1
  KIND_LABEL='gba rom' KIND_PLATFORM=gba ITEM_MODE=rom
}

# ── Atari 7800 ────────────────────────────────────────────────────────────────
# The A78 header, per MAME's a78_slot.cpp: byte 0 is the header version and
# bytes 1..16 are "ATARI7800" space-padded. A dump without it is refused: the
# header is what tells an emulator the mapper.
atari7800_preflight() {
  zipper_preflight
  ITEM_EXTS=(a78)
  PLATFORM_EXPECT=atari7800
}
atari7800_classify() {
  KIND_LABEL='' ITEM_MODE='' EXTRA_SPACE=0 KIND_PLATFORM=''
  [[ $(hex_at "$1" 1 9) == 415441524937383030 ]] || return 1 # "ATARI7800"
  KIND_LABEL='a78 rom' KIND_PLATFORM=atari7800 ITEM_MODE=rom
}

# ── Atari 8-bit ───────────────────────────────────────────────────────────────
# Three container kinds, each with a signature the atari800 emulator's own
# source checks: an .atr disk starts 0x96 0x02 (afile.h, AFILE_ATR_MAGIC1/2), a
# .car cartridge starts "CART" (cartridge.c), and an .xex executable starts
# with the 0xFFFF marker its loader skips (binload.c).
atari800_preflight() {
  zipper_preflight
  ITEM_EXTS=(atr xex car)
  PLATFORM_EXPECT=atari800
}
atari800_classify() {
  KIND_LABEL='' ITEM_MODE='' EXTRA_SPACE=0 KIND_PLATFORM=''
  case $(ext_of "$1") in
    atr)
      [[ $(hex_at "$1" 0 2) == 9602 ]] || return 1
      KIND_LABEL='atr disk'
      ;;
    car)
      [[ $(hex_at "$1" 0 4) == 43415254 ]] || return 1
      KIND_LABEL='car cartridge'
      ;;
    xex)
      [[ $(hex_at "$1" 0 2) == ffff ]] || return 1
      KIND_LABEL='xex executable'
      ;;
    *) return 1 ;;
  esac
  KIND_PLATFORM=atari800 ITEM_MODE=rom
}

# ── Atari 2600 and 5200: no signature ────────────────────────────────────────
# Raw program bytes with no header, so these consoles are explicit-only and
# never guessed. The file is accepted by extension and a size ceiling,
# KIND_PLATFORM stays empty, and the log says so on every item.
atari2600_preflight() {
  zipper_preflight
  ITEM_EXTS=(a26 bin)
  PLATFORM_EXPECT=''
}
atari2600_classify() { nosig_classify "$1" $((64 * 1024)) 'atari2600 rom'; }
atari5200_preflight() {
  zipper_preflight
  ITEM_EXTS=(a52 bin)
  PLATFORM_EXPECT=''
}
atari5200_classify() { nosig_classify "$1" $((64 * 1024)) 'atari5200 rom'; }
nosig_classify() { # $1 file, $2 size ceiling, $3 label
  KIND_LABEL='' ITEM_MODE='' EXTRA_SPACE=0 KIND_PLATFORM=''
  local sz
  sz=$(file_size "$1")
  ((sz > 0 && sz <= $2)) || return 1
  KIND_LABEL="$3 (no signature; accepted by extension)" ITEM_MODE=rom
}

# ══ validate-only consoles ═══════════════════════════════════════════════════
# n64, nds and 3ds have a signature but no compressed format worth producing.
# They exist so that --validate (and auto's report) can name them. Every other
# mode is refused in this preflight, the one hook every mode runs.
nocompress_preflight() {
  [[ $MODE == validate ]] || die "--console $CONSOLE is validate-only: its emulators read the raw file, and nothing is gained by compressing it"
  TOOL_VERSION=none
  SHEET_EXTS=() COMP_EXTS=() KEPT_EXTS=() SIDECAR_EXTS=()
  OUT_EXT='' PEEK_BYTES=512 PLATFORM_EXPECT=$CONSOLE
  KIND_LABEL='' ITEM_MODE='' EXTRA_SPACE=0 KIND_PLATFORM=''
}
# Nintendo 64: mupen64plus-core's rom.c -- three byte orders of one header,
# each a container of the same ROM, with the size rules it applies.
n64_preflight() {
  nocompress_preflight
  ITEM_EXTS=(z64 v64 n64)
}
n64_ident() {
  local sz
  sz=$(file_size "$1") || return 0
  case $(hex_at "$1" 0 4) in
    80371240) printf n64 ;;                    # z64, native big-endian
    37804012) ((sz % 2 == 0)) && printf n64 ;; # v64, byte-swapped
    40123780) ((sz % 4 == 0)) && printf n64 ;; # n64, little-endian
  esac
  return 0
}
# Nintendo DS: melonDS's NDS_Header.h. The 156-byte Nintendo logo at 0xC0 (the
# GBA logo; its CRC-16 is 0xCF56, which GBATEK documents at 0x15C) followed by
# that CRC, little-endian.
nds_preflight() {
  nocompress_preflight
  ITEM_EXTS=(nds dsi)
}
nds_ident() {
  [[ $(hex_at "$1" $((0xC0)) 156) == "$GBA_LOGO" && $(hex_at "$1" $((0x15C)) 2) == 56cf ]] && printf nds
  return 0
}
# Nintendo 3DS: an NCSD image -- GodMode9's ncsd.h, a 0x100-byte signature then
# the four-byte magic "NCSD".
3ds_preflight() {
  nocompress_preflight
  ITEM_EXTS=(3ds cci)
}
3ds_ident() {
  [[ $(hex_at "$1" $((0x100)) 4) == 4e435344 ]] && printf 3ds
  return 0
}

# ── the reverse flow, dolphin side ────────────────────────────────────────────
# RVZ, GCZ and WIA all carry a 4-byte magic at offset 0 and are all converted
# back to a plain .iso by dolphin-tool. Verification and the SHA-1 proof are the
# forward flow's: verify exits 0 on a damaged file too, and only its verdict tells.
dolphin_decompress_classify() { # $1 file -> prints rvz|wia|gcz, or fails
  case $(hex_at "$1" 0 4) in
    52565a01) printf rvz ;; # "RVZ\x01"
    57494101) printf wia ;; # "WIA\x01"
    01c00bb1) printf gcz ;; # Dolphin's kBlobCookie 0xB10BC001, little-endian
    *) return 1 ;;
  esac
}
dolphin_decompress_primary() { printf '%s.iso' "$3"; }
dolphin_decompress_size() { :; } # dolphin-tool does not report the raw size; crosscheck compares SHA-1 instead
dolphin_decompress_verify() { dolphin_verify "$1"; }
dolphin_decompress() { # $1 file, $2 kind, $3 work dir, $4 stem -> DECOMP_OUTS
  run_tool dolphin-tool convert -i "$1" -o "$3/$4.iso" -f iso || return 1
  DECOMP_OUTS=("$3/$4.iso")
}
dolphin_decompress_crosscheck() { # $1 file, $2 kind, $3 work dir, $4 stem
  dolphin_crosscheck "$1" disc "$1" "$3/$4.iso"
}

# Lossless proof: the disc hash of the source must equal the disc hash of the
# RVZ.
dolphin_crosscheck() { # $1 input, $2 mode, $3 path to hash against (see dolphin_prepare), $4 output (.part)
  local a b
  ((SKIP_HASHCHECK)) && {
    warn "hash cross-check skipped (WII_SKIP_HASHCHECK=1)"
    return 0
  }
  log "  cross-checking SHA-1 of ${3#./} vs output"
  a=$(wii_sha1 "${3:-$1}") || a=
  b=$(wii_sha1 "$4") || b=
  [[ $a =~ ^[0-9a-f]{40}$ && $b =~ ^[0-9a-f]{40}$ ]] || {
    err "could not compute SHA-1 (source: '${a:-?}', output: '${b:-?}')"
    return 1
  }
  [[ $a == "$b" ]] || {
    err "SHA-1 mismatch: source $a != output $b"
    return 1
  }
  return 0
}

# ================================================================ profile: gamecube (= wii path)
# Same tool, container formats and lossless proof as Wii discs; only the
# expected platform differs, so that misplaced discs get a warning.
PLATFORM_EXPECT='' # gamecube | wii | playstation | saturn | dreamcast | '' (any)
KIND_PLATFORM=''   # what the bytes say, set by the classifiers ('' = could not tell)
gamecube_preflight() {
  wii_preflight
  PLATFORM_EXPECT=gamecube
}

# A disc of another platform than the run's is converted all the same (the
# output is correct) but reported, because it is probably in the wrong folder.
platform_note() { # $1 desc
  [[ -n $PLATFORM_EXPECT && -n $KIND_PLATFORM ]] || return 0
  [[ $KIND_PLATFORM == "$PLATFORM_EXPECT" ]] || warn "$1 is a $KIND_PLATFORM disc in a --console $CONSOLE run (converted anyway)"
  return 0
}

# ---------------------------------------------------------------- profile dispatch
declare -a COMPANIONS=() COMP_EXTS=()
KIND_LABEL='' ITEM_MODE='' CONV_INPUT='' CONV_MODE='' CONV_EXPECT='' PEEK_BYTES=0
declare -a CHDMAN_DVD_ARGS=() # extra createdvd arguments a profile may set (psp: -hs 2048)
EXTRA_SPACE=0                 # bytes an intermediate file will need (set by classify)
# Each console is a chain of profiles, most specific first; an operation
# resolves to the first profile in the chain that defines it, so a console only
# implements what it overrides.
declare -A PROFILE_CHAIN=(
  [ps2]="ps2 chdman"
  [ps1]="ps1 ps2 chdman"
  [saturn]="saturn ps1 ps2 chdman"
  [dreamcast]="dreamcast ps1 ps2 chdman"
  [wii]="wii dolphin"
  [gamecube]="gamecube wii dolphin"
  [megacd]="megacd ps1 ps2 chdman"
  [psp]="psp ps2 chdman"
  [gb]="gb zipper"
  [gba]="gba zipper"
  [atari7800]="atari7800 zipper"
  [atari800]="atari800 zipper"
  [atari2600]="atari2600 zipper"
  [atari5200]="atari5200 zipper"
  [n64]="n64 nocompress"
  [nds]="nds nocompress"
  [3ds]="3ds nocompress"
)
p_resolve() { # $1 op -> prints the function implementing it for $CONSOLE
  local prof
  for prof in ${PROFILE_CHAIN[$CONSOLE]}; do
    if declare -F "${prof}_$1" > /dev/null; then
      printf '%s' "${prof}_$1"
      return 0
    fi
  done
  die "no profile in chain '${PROFILE_CHAIN[$CONSOLE]}' implements $1"
}
p_preflight() { "$(p_resolve preflight)"; }
p_classify() { "$(p_resolve classify)" "$@"; }
p_companions() { "$(p_resolve companions)" "$@"; }
p_prepare() { "$(p_resolve prepare)" "$@"; }
p_convert() { "$(p_resolve convert)" "$@"; }
p_verify() { "$(p_resolve verify)" "$@"; }
p_crosscheck() { "$(p_resolve crosscheck)" "$@"; }
p_decompress_classify() { "$(p_resolve decompress_classify)" "$@"; }
p_decompress_primary() { "$(p_resolve decompress_primary)" "$@"; }
p_decompress_size() { "$(p_resolve decompress_size)" "$@"; }
p_decompress_verify() { "$(p_resolve decompress_verify)" "$@"; }
p_decompress() { "$(p_resolve decompress)" "$@"; }
p_decompress_crosscheck() { "$(p_resolve decompress_crosscheck)" "$@"; }

# ---------------------------------------------------------------- multi-disc sets (--m3u)
# "Game (USA) (Disc 2) (Subtitle)" -> SET_BASE="Game (USA)", SET_DISC=2. The base is the
# name *before* the token because Redump puts per-disc subtitles after it.
SET_BASE='' SET_DISC=''
disc_set_of() { # $1 stem
  local re='^(.*[^ ]) *\(([Dd][Ii][Ss][CcKk]|[Cc][Dd]|[Dd][Vv][Dd]) ([0-9]+|[A-Za-z])( [Oo][Ff] [0-9]+)?\)( .*)?$'
  SET_BASE='' SET_DISC=''
  [[ $1 =~ $re ]] || return 1
  SET_BASE=${BASH_REMATCH[1]}
  SET_DISC=${BASH_REMATCH[3]}
  return 0
}
disc_sort_key() { # numeric disc numbers sort as numbers, letters as A=1, B=2, …
  if [[ $1 =~ ^[0-9]+$ ]]; then printf '%d' "$((10#$1))"; else printf '%d' "$(($(printf '%d' "'${1^^}") - 64))"; fi
}
# Where a disc of set $2 living in directory $1 belongs: "$1/$2", unless $1 already is that folder.
group_dir_for() { # $1 dir, $2 base
  if [[ ${1##*/} == "$2" ]]; then printf '%s' "$1"; else printf '%s/%s' "$1" "$2"; fi
}

# What becomes of the playlist that a set already has. Returns 0 if each line of it is a disc of the
# set, in whatever format, so that the new one can take its place; 2 if it cannot be read. Else
# M3U_MERGED is the old one, in which only the discs that are gone have their new names, and
# M3U_CHANGED is 1 if there are any.
M3U_MERGED='' M3U_CHANGED=0
m3u_merge() { # $1 playlist, $2 the new one: a sort key, a tab and a name a line, $3 base of the set
  local line name cr label dir=${1%/*} foreign=0
  local -A discs=()
  M3U_MERGED='' M3U_CHANGED=0
  [[ -e $1 || -L $1 ]] || return 0
  [[ -f $1 && -r $1 ]] || return 2
  while IFS=$'\t' read -r _ name; do [[ -z $name ]] || discs[$(stem_of "$name")]=$name; done <<< "$2"
  while IFS= read -r line || [[ -n $line ]]; do
    cr=''
    [[ $line != *$'\r' ]] || cr=$'\r'
    line=${line%$'\r'}
    label=''
    if [[ $line == \#* ]]; then # a comment can end in a disc's name
      foreign=1
      M3U_MERGED+=$line$cr$'\n'
      continue
    fi
    if [[ $line == *'|'* ]]; then # RetroArch's label
      label="|${line#*|}"
      line=${line%%|*}
      foreign=1
    fi
    name=$(stem_of "$line") # empty for a line that ends in a slash, and no subscript then
    if [[ -n $name && -n ${discs[$name]:-} ]]; then
      if [[ ! -e $dir/$line && ! ($line == /* && -e $line) ]]; then
        line=${discs[$name]}
        M3U_CHANGED=1
      fi
    elif [[ -n $line ]]; then
      # one that this wrote, of a disc removed since, is no loss
      [[ $line != */* && $line == *."$OUT_EXT" && ! -e $dir/$line ]] &&
        disc_set_of "$name" && [[ $SET_BASE == "$3" ]] || foreign=1
    fi
    M3U_MERGED+=$line$label$cr$'\n'
  done < "$1"
  ((! foreign))
}

# Post-pass: gather every output that carries a disc token into its game folder
# and (re)write the playlist there. Nothing leaves the directory tree.
m3u_pass() {
  local -a outs=() keys=()
  local -A groups=()
  local f dir stem k gdir list tmp old side n n_sets=0 n_moved=0
  outs=(./*."$OUT_EXT" "${DRY_OUTS[@]}")
  # discs already sitting in their own game folder (one level down) take part too, so a
  # later disc joins an existing set and the playlist is kept complete
  for f in ./*/*."$OUT_EXT"; do
    disc_set_of "$(stem_of "$f")" && [[ $(basename -- "$(dirname -- "$f")") == "$SET_BASE" ]] && outs+=("$f")
  done
  if ((RECURSIVE)); then
    while IFS= read -r -d '' f; do outs+=("$f"); done < <(find . \( -name '.?*' -prune \) -o -type f -path './*/*' -iname "*.$OUT_EXT" -print0 2> /dev/null | sort -z)
  fi
  for f in "${outs[@]}"; do
    [[ -f $f ]] || ((DRY_RUN)) || continue
    stem=$(stem_of "$f")
    disc_set_of "$stem" || continue
    dir=$(dirname -- "$f")
    # a disc already inside its own game folder groups with that folder, not deeper
    [[ ${dir##*/} == "$SET_BASE" ]] && dir=$(dirname -- "$dir")
    k=$dir$'\t'$SET_BASE
    if [[ -z ${groups[$k]:-} ]]; then
      keys+=("$k")
      groups[$k]=$f
    else
      groups[$k]+=$'\n'$f
    fi
  done
  ((${#keys[@]})) || {
    log "=== m3u: no multi-disc sets found (names need a token like \"(Disc 2)\")"
    return 0
  }
  if ((DRY_RUN)); then log "=== m3u (dry-run): sets that would be grouped:"; else log "=== m3u: grouping multi-disc sets"; fi
  for k in "${keys[@]}"; do
    dir=${k%%$'\t'*}
    stem=${k#*$'\t'} # the base name
    usable_stem "$stem" || continue
    gdir=$(group_dir_for "$dir" "$stem")
    n_sets=$((n_sets + 1))
    if ((DRY_RUN)); then
      log "    ${gdir#./}/  <- $(printf '%s\n' "${groups[$k]}" | sed 's#^\./##' | tr '\n' ' ')"
      continue
    fi
    if [[ -e $gdir && ! -d $gdir ]]; then
      err "m3u: cannot create folder ${gdir#./}: a file with that name exists"
      M3U_ERRORS=$((M3U_ERRORS + 1))
      continue
    fi
    mkdir -p -- "$gdir" || {
      err "m3u: cannot create folder ${gdir#./}"
      M3U_ERRORS=$((M3U_ERRORS + 1))
      continue
    }
    while IFS= read -r f; do
      [[ -n $f ]] || continue
      [[ $(dirname -- "$f") -ef $gdir ]] && continue
      if [[ -e $gdir/${f##*/} ]]; then
        err "m3u: ${gdir#./}/${f##*/} already exists; leaving ${f#./} where it is"
        M3U_ERRORS=$((M3U_ERRORS + 1))
        continue
      fi
      mv -n -- "$f" "$gdir/" || {
        err "m3u: could not move ${f#./} into ${gdir#./}"
        M3U_ERRORS=$((M3U_ERRORS + 1))
        continue
      }
      n_moved=$((n_moved + 1))
      log "  grouped: ${f#./} -> ${gdir#./}/"
      # the --flatten source-hash sidecar travels with its output: a later lift
      # looks for it beside the output
      side=$(src_sidecar_of "$f")
      [[ -f $side ]] && mv -n -- "$side" "$gdir/" 2> /dev/null
      find_sidecars "$(dirname -- "$f")" "$(stem_of "$f")"
      for side in "${SIDECARS[@]}"; do
        [[ ! -e $gdir/${side##*/} ]] || continue
        if mv -n -- "$side" "$gdir/"; then
          log "  grouped sidecar: ${side#./} -> ${gdir#./}/"
        else
          err "m3u: could not move sidecar ${side#./} into ${gdir#./}"
          M3U_ERRORS=$((M3U_ERRORS + 1))
        fi
      done
    done <<< "${groups[$k]}"
    # (re)write the playlist from what is really in the folder, in disc order
    list=''
    for f in "$gdir"/*."$OUT_EXT"; do
      disc_set_of "$(stem_of "$f")" || continue
      [[ $SET_BASE == "$stem" ]] || continue
      list+="$(disc_sort_key "$SET_DISC")"$'\t'"${f##*/}"$'\n'
    done
    if [[ -z $list ]]; then
      err "m3u: no disc of '$stem' ended up in ${gdir#./}; playlist not written"
      M3U_ERRORS=$((M3U_ERRORS + 1))
      continue
    fi
    tmp=$gdir/.$stem.m3u.part
    old=0
    m3u_merge "$gdir/$stem.m3u" "$list" "$stem" || old=$?
    if ((old == 2)); then
      err "m3u: ${gdir#./}/$stem.m3u cannot be read; left as it is"
      M3U_ERRORS=$((M3U_ERRORS + 1))
      continue
    elif ((old)); then
      warn "m3u: ${gdir#./}/$stem.m3u has more in it than the discs of this set: only the files that are gone get their new names, and no disc is added"
      ((M3U_CHANGED)) || continue
      # where a link leads: it can be the user's own
      if ! { printf '%s' "$M3U_MERGED" > "$tmp" && chmod --reference="$gdir/$stem.m3u" -- "$tmp" && mv -f -- "$tmp" "$(realpath -- "$gdir/$stem.m3u")"; }; then
        rm -f -- "$tmp"
        err "m3u: could not write ${gdir#./}/$stem.m3u"
        M3U_ERRORS=$((M3U_ERRORS + 1))
      fi
      continue
    fi
    if printf '%s' "$list" | sort -t $'\t' -k1,1n | cut -f2- > "$tmp" && mv -f -- "$tmp" "$gdir/$stem.m3u"; then
      M3U_FILES+=("$gdir/$stem.m3u")
      n=$(grep -c . -- "$gdir/$stem.m3u" || :)
      log "  playlist: ${gdir#./}/$stem.m3u ($n disc(s))"
    else
      rm -f -- "$tmp"
      err "m3u: could not write ${gdir#./}/$stem.m3u"
      M3U_ERRORS=$((M3U_ERRORS + 1))
    fi
  done
  ((DRY_RUN)) || log "  m3u: $n_sets set(s), $n_moved file(s) moved, $M3U_ERRORS error(s)"
  return 0
}

# ---------------------------------------------------------------- the conversion core
# convert_and_publish OUT WORKDIR DESC INPUT MODE EXPECT
# On success the verified output is at OUT and the function returns 0.
convert_and_publish() {
  local dir busy rc=0
  dir=$(dirname -- "$1")
  # The run's lock is on its own directory; this one meets a run that began in another.
  exec {busy}< "$dir" || return 1
  if flock -n "$busy"; then
    _convert_and_publish "$@" || rc=$?
  else
    err "another $SCRIPT_NAME is converting into $dir"
    rc=1
  fi
  exec {busy}<&-
  return "$rc"
}
_convert_and_publish() {
  local out=$1 wdir=$2 desc=$3 input=$4 mode=$5 expect=$6
  local part=$out.part logf=$wdir/.tool.log

  rm -f -- "$part" # stale leftover from a killed run
  CUR_PART=$part
  p_convert "$input" "$mode" "$part" "$logf" || return 1
  [[ -s $part ]] || {
    err "converter reported success but produced no output for $desc"
    return 1
  }

  log "  verifying: ${part#./}"
  p_verify "$part" || return 1
  UNCOUNTED=0
  p_crosscheck "$input" "$mode" "$expect" "$part" || return 1

  # mv -n: whether a skipped rename exits 0 or 1 varies by coreutils version
  # (9.2/9.3/9.5), so the outcome is checked on disk.
  mv -n -- "$part" "$out" || {
    err "could not rename $part -> $out"
    return 1
  }
  [[ -f $out && ! -e $part ]] || {
    err "rename did not take effect for $desc (does $out already exist?)"
    return 1
  }
  CUR_PART=
  # Flush the new file and its directory entry to disk before any source is deleted,
  # so a crash right after the deletion cannot leave us with neither file.
  sync -f -- "$out" 2> /dev/null || sync 2> /dev/null || {
    err "could not sync $out to disk; not deleting sources"
    return 1
  }
  return 0
}

# ---------------------------------------------------------------- item handlers
# Each returns 0 = converted, 1 = failed (sources kept), 2 = skipped, 3 = kept on purpose.

# After a verified output is in place: report, put sidecars next to it, drop the
# scratch dir, delete the sources, prune. An archive's sidecars are in the
# scratch dir, so they are placed before it goes away.
finish_item() { # $1 out, $2 source bytes, $3 stem, $4 sidecar source dir, $5 source dir, $6.. sources to delete
  local out=$1 total=$2 stem=$3 sidecar_dir=$4 src_dir=$5
  shift 5
  log "  OK: ${out#./} ($(human "$(file_size "$out")") from $(human "$total") image)"
  if ((UNCOUNTED)); then
    warn "sources kept: a file of the cue has no track, two sector sizes, or a track of an unusual type, so nothing shows that ${out#./} holds all of it"
    local KEEP=1 # for all that this calls
  fi
  local out_stem=${out##*/}
  out_stem=${out_stem%.*}
  place_sidecars "$stem" "$sidecar_dir" "$(dirname -- "$out")" "$out_stem" || {
    err "could not place a sidecar file next to ${out#./}; removed it, sources kept"
    rm -f -- "$out" # or the next run would skip this source as already converted
    cleanup_partial
    return 1
  }
  # Only now: the record lets a later run delete this source as a duplicate.
  write_src_sidecar "$out" "$@"
  if [[ -n $CUR_WORK ]]; then
    rm -rf -- "${CUR_WORK:?}"
    CUR_WORK=
  fi
  remove_sources "$@" || return 1
  ((KEEP)) || prune_empty_dirs "$src_dir"
  return 0
}

# The output exists where it would be written — or, with --m3u, already grouped in its
# game folder (a disc must not be converted twice just because it was grouped).
output_exists() { # $1 out path, $2 stem
  [[ -e $1 || -n ${PLANNED[$1]:-} ]] && return 0
  ((M3U)) || return 1
  disc_set_of "$2" || return 1
  [[ -e $(group_dir_for "$(dirname -- "$1")" "$SET_BASE")/${1##*/} ]]
}

# ── --flatten collisions ─────────────────────────────────────────────────────
# Two nested sources can lift to the same top-level name. output_exists alone
# would skip the second, which is right for a rerun and wrong for a different
# file that merely shares a name. So a lifted source that collides is resolved
# by content:
#   same source as the existing output  -> the duplicate source is removed
#   different                           -> the output becomes "Stem (n).ext",
#                                          n from 1, companions renamed alike
#
# .<out>.src, written beside every output under --flatten, holds the SHA-1 of
# the source set (every file the item consumed, sorted by name and concatenated)
# and the output's size, which is re-checked so that a replaced output does not
# inherit a stale claim. An output without one cannot be compared and takes the
# (n) path. Only --flatten runs pay for the hashing.
src_sidecar_of() { printf '%s/.%s.src' "$(dirname -- "$1")" "${1##*/}"; }
write_src_sidecar() { # $1 out, $2.. the source files
  ((FLATTEN)) || return 0
  local out=$1
  shift
  printf '%s %s%s\n' "$(sha1_of_set "$@")" "$(file_size "$out")" "$( ((UNCOUNTED)) && printf ' uncounted')" > "$(src_sidecar_of "$out")" 2> /dev/null || :
}
sha1_of_set() { printf '%s\0' "$@" | sort -z | xargs -0 cat -- | sha1sum | cut -c1-40; }
# The source set of a candidate: the item plus whatever the profile says it
# owns (a cue's bins, a gdi's tracks). Archives own nothing beyond themselves.
# The item comes last: a sheet is deleted after its tracks, so that an interrupted
# deletion leaves nothing unowned.
source_set_of() { # $1 item -> SRCSET
  SRCSET=("$1")
  is_archive "$1" && return 0
  if p_companions "$1" 2> /dev/null; then SRCSET=("${COMPANIONS[@]}" "$1"); fi
}
# $1 wanted out. The caller must have filled SRCSET with source_set_of: this
# runs inside $(...), and a subshell assignment never reaches the parent. Returns
# 0 and prints the out path to use, or 1 = duplicate (caller removes SRCSET and
# stops), and prints the output that was made of the same source.
resolve_collision() {
  local out=$1 sc rec stem ext n=1 made was
  if [[ -n ${PLANNED[$out]:-} ]]; then # dry run: no output to ask, so compare the sources
    rec=$(sha1_of_set "${SRCSET[@]}")
    source_set_of "${PLANNED[$out]}"
    [[ $rec == "$(sha1_of_set "${SRCSET[@]}")" ]] && {
      printf '%s' "$out"
      return 1
    }
  else
    # Also what an earlier run named "Stem (n)", or --m3u moved into its folder.
    if [[ ! -e $out ]] && disc_set_of "$(stem_of "$out")"; then
      out=$(group_dir_for "$(dirname -- "$out")" "$SET_BASE")/${out##*/}
    fi
    rec=$(sha1_of_set "${SRCSET[@]}")
    for made in "$out" "${out%.*} ("*").${out##*.}"; do
      sc=$(src_sidecar_of "$made")
      if [[ -f $sc && -f $made ]] && was=$(< "$sc") && [[ ${was% uncounted} == "$rec $(file_size "$made")" ]]; then
        printf '%s' "$made"
        return 1
      fi
    done
    out=$1
  fi
  stem=${out%.*} ext=${out##*.}
  while [[ -e "$stem ($n).$ext" || -n ${PLANNED["$stem ($n).$ext"]:-} ]]; do n=$((n + 1)); done
  printf '%s' "$stem ($n).$ext"
}
# The duplicate's sources go, but only while the output they duplicate still
# verifies: they may be the last good copy.
drop_duplicate() { # $1 existing output, $2 item, $3.. its sources -> 4 (duplicate) or 1
  local out=$1 item=$2
  shift 2
  if grep -qs ' uncounted$' -- "$(src_sidecar_of "$out")"; then
    log "SKIP (${out#./} was made of it, but could not be checked against it): ${item#./}"
    return 2
  fi
  log "DUPLICATE (same source as ${out#./}): ${item#./}"
  ((DRY_RUN)) && return 4
  p_verify "$out" || {
    err "${out#./} no longer verifies; keeping ${item#./}"
    return 1
  }
  remove_sources "$@" || return 1
  ((KEEP)) || prune_empty_dirs "$(dirname -- "$item")"
  return 4
}
# Whether this candidate is a source being LIFTED by --flatten, as opposed to a
# top-level one (which collides only with itself on a rerun).
is_lifted() { ((FLATTEN)) && [[ $(dirname -- "$1") != . ]]; }

# Strict member policy shared by all archive kinds. Sets ARCH_PRIMARY (the member the
# converter is pointed at: the sheet if there is one, else the single image) and the
# counts used after extraction. Returns 1 (with a message) on anything unexpected.
declare -a ARCH_MEMBERS=()
ARCH_PRIMARY='' ARCH_N=0
archive_policy() { # $1 archive path, $2 kind, $3 member list (newline separated)
  local line e n_img=0 n_sheet=0 img='' sheet=''
  ARCH_MEMBERS=() ARCH_PRIMARY='' ARCH_N=0
  while IFS= read -r line; do
    [[ -z $line ]] && continue
    [[ $line == */ ]] && {
      err "${1#./}: contains a directory ($line) — not a flat disc archive"
      return 1
    }
    [[ $line == */* ]] && {
      err "${1#./}: member is in a subdirectory ($line)"
      return 1
    }
    e=$(ext_of "$line")
    if in_list "$e" "${SHEET_EXTS[@]}"; then
      sheet=$line
      n_sheet=$((n_sheet + 1))
    elif in_list "$e" "${ITEM_EXTS[@]}" || { [[ -z $e ]] && [[ $2 == gz || $2 == xz ]]; }; then
      img=$line
      n_img=$((n_img + 1))
    elif in_list "$e" "${COMP_EXTS[@]}" || in_list "$e" "${SIDECAR_EXTS[@]}"; then
      :
    else
      err "${1#./}: unexpected member '$line' — refusing to guess; unpack it by hand"
      return 1
    fi
    ARCH_MEMBERS+=("$line")
  done <<< "$3"
  ((n_img >= 1)) || {
    err "${1#./}: no disc image inside"
    return 1
  }
  ((n_sheet <= 1)) || {
    err "${1#./}: more than one ${SHEET_EXTS[0]:-sheet} inside"
    return 1
  }
  if ((n_sheet == 1)); then
    ARCH_PRIMARY=$sheet
  else
    ((n_img == 1)) || {
      err "${1#./}: several images and nothing that binds them"
      return 1
    }
    ARCH_PRIMARY=$img
  fi
  ARCH_N=${#ARCH_MEMBERS[@]}
  return 0
}

process_archive() { # $1 = archive path
  local arc=$1 kind stem out members total wdir src_dir probe g hit c
  local DESC=${arc#./}
  kind=$(archive_kind "$arc")
  stem=$(archive_stem "$arc")
  src_dir=$(dirname -- "$arc")
  out=$(out_dir_for "$arc")/$stem.$OUT_EXT
  usable_stem "$stem" || {
    err "unusable file name (no stem): $DESC"
    return 1
  }
  output_exists "$out" "$stem" && {
    if is_lifted "$arc"; then
      local resolved
      SRCSET=("$arc")
      if resolved=$(resolve_collision "$out"); then
        out=$resolved # stem stays the SOURCE stem
        warn "$DESC: ${arc##*/} exists at the top level with different content; writing ${out#./}"
      else
        drop_duplicate "$resolved" "$arc" "$arc"
        return
      fi
    else
      log "SKIP (output exists): $DESC"
      return 2
    fi
  }

  members=$(archive_list "$arc" 2>&1) || {
    err "cannot list $DESC: $members"
    return 1
  }
  archive_policy "$arc" "$kind" "$members" || return 1
  total=$(archive_size "$arc" 2> /dev/null) || total=
  [[ $total =~ ^[0-9]+$ ]] || {
    err "$DESC: cannot read uncompressed size"
    return 1
  }

  if ((DRY_RUN)); then
    local kind_label="unknown"
    if in_list "$(ext_of "$ARCH_PRIMARY")" "${SHEET_EXTS[@]}"; then
      kind_label="cd ($(ext_of "$ARCH_PRIMARY") in archive)"
    else
      probe=$(mktemp) || return 1
      if archive_peek "$arc" "$ARCH_PRIMARY" "$probe" "$total" "$PEEK_BYTES" && p_classify "$probe" partial; then
        kind_label=$KIND_LABEL
      fi
      rm -f -- "$probe"
    fi
    ((total * 2 > MAX_NEED)) && MAX_NEED=$((total * 2))
    DRY_OUTS+=("$out")
    PLANNED[$out]=$arc
    log "DRY-RUN: $DESC -> ${out#./}  [$kind_label, unpacked $(human "$total"), peak need ~$(human $((total * 2)))]"
    [[ $kind_label != unknown ]] || {
      err "$DESC: could not classify the image inside"
      return 1
    }
    return 0
  fi

  # peak usage: extracted image + worst-case (incompressible) output while the archive still exists
  need_space $((total * 2 + 64 * 1024 * 1024)) "$DESC" || return 1

  wdir=$(item_workdir "$stem") || {
    err "cannot create work dir under $WORK"
    return 1
  }
  CUR_WORK=$wdir
  log "  extracting $DESC ($(human "$total"), $kind)"
  if ! archive_extract "$arc" "$wdir" "$wdir/.extract.log"; then
    err "extraction failed (bad CRC / truncated / encrypted / unsupported) for $DESC"
    tail -n 4 "$wdir/.extract.log" | sed 's/^/    | /' >&2
    keep_failure_log "$wdir/.extract.log" "$kind" "$DESC"
    abandon_item "$DESC" || return 1
  fi
  # Re-derive the names from what actually landed on disk (tools may render non-ASCII
  # names differently in listings than on extraction), then apply the same policy again.
  local -a got=("$wdir"/*)
  ((${#got[@]} == ARCH_N)) || {
    err "$DESC: extracted ${#got[@]} file(s) but the listing had $ARCH_N"
    abandon_item "$DESC" || return 1
  }
  local primary=''
  for g in "${got[@]}"; do
    if in_list "$(ext_of "$g")" "${SHEET_EXTS[@]}"; then primary=$g; fi
  done
  if [[ -z $primary ]]; then
    for g in "${got[@]}"; do
      if in_list "$(ext_of "$g")" "${ITEM_EXTS[@]}" || [[ $(ext_of "$g") == '' ]]; then primary=$g; fi
    done
  fi
  [[ -n $primary && -f $primary ]] || {
    err "$DESC: no image found after extraction"
    abandon_item "$DESC" || return 1
  }
  p_classify "$primary" || {
    err "$DESC: '${primary##*/}' is not a recognizable ${CONSOLE} disc image"
    abandon_item "$DESC" || return 1
  }
  [[ $ITEM_MODE != kept ]] || {
    err "$DESC: '${primary##*/}' is $KIND_LABEL — nothing to convert; unpack it by hand"
    abandon_item "$DESC" || return 1
  }
  platform_note "$DESC"
  # every extracted file must be the primary or one of its companions, or deleting the
  # archive would lose it
  ((EXTRA_SPACE == 0)) || need_space $((EXTRA_SPACE + total)) "$DESC (intermediate)" || abandon_item "$DESC" || return 1
  p_companions "$primary" || abandon_item "$DESC" || return 1
  for g in "${got[@]}"; do
    [[ $g == "$primary" ]] && continue
    in_list "$(ext_of "$g")" "${SIDECAR_EXTS[@]}" && continue
    hit=0
    for c in "${COMPANIONS[@]}"; do [[ $g == "$c" ]] && {
      hit=1
      break
    }; done
    ((hit)) || {
      err "$DESC: '${g##*/}' is not part of '${primary##*/}' — refusing to convert and delete"
      abandon_item "$DESC" || return 1
    }
  done
  p_prepare "$primary" "$wdir" || abandon_item "$DESC" || return 1

  convert_and_publish "$out" "$wdir" "$DESC" "$CONV_INPUT" "$CONV_MODE" "$CONV_EXPECT" || abandon_item "$DESC" || return 1
  finish_item "$out" "$total" "$stem" "$wdir" "$src_dir" "$arc"
}

# ── --decompress: one compressed file back to its sources ────────────────────
# The forward flow reversed, through the same profile interface: classify,
# verify the compressed file, extract into the work dir under the final names,
# cross-check, move into place, delete the compressed source (unless --keep),
# prune.
declare -a DECOMP_OUTS=()   # set by p_decompress: the files it produced in the work dir
process_decompress_item() { # $1 = a .chd / .rvz / ...
  local item=$1 stem out_dir kind wdir need f dst
  local DESC=${item#./}
  stem=$(stem_of "$item")
  usable_stem "$stem" || {
    err "unusable file name (no stem): $DESC"
    return 1
  }
  kind=$(p_decompress_classify "$item") || {
    err "$DESC: not a ${CONSOLE} ${OUT_EXT} this script can reverse"
    return 1
  }
  out_dir=$(out_dir_for "$item")
  # The primary output decides collisions and playlists; each toolchain names it.
  local primary primary_name
  primary_name=$(p_decompress_primary "$item" "$kind" "$stem")
  primary=$out_dir/$primary_name
  if [[ -e $primary ]]; then
    if is_lifted "$item"; then
      local resolved
      SRCSET=("$item")
      if resolved=$(resolve_collision "$primary"); then
        # the (n) stem applies to every extracted file
        stem=${resolved##*/}
        stem=${stem%.*}
        primary_name=$(p_decompress_primary "$item" "$kind" "$stem")
        warn "$DESC: ${primary##*/} exists at the top level with different content; writing as ${stem}"
      else
        if grep -qs ' uncounted$' -- "$(src_sidecar_of "$resolved")"; then
          log "SKIP (${resolved#./} was made of it, but could not be checked against it): $DESC"
          return 2
        fi
        log "DUPLICATE (same source as ${resolved#./}): $DESC"
        ((DRY_RUN)) || {
          remove_sources "$item" || return 1
          ((KEEP)) || prune_empty_dirs "$(dirname -- "$item")"
        }
        return 4
      fi
    else
      log "SKIP (output exists): $DESC"
      return 2
    fi
  fi
  need=$(p_decompress_size "$item")
  need=${need:-$(file_size "$item")}
  if ((DRY_RUN)); then
    case $kind in
      cd) log "DRY-RUN: $DESC -> ${stem}.cue + ${stem}.bin  [$kind, ~$(human "$need")]" ;;
      *) log "DRY-RUN: $DESC -> $primary_name  [$kind, $(human "$need")]" ;;
    esac
    return 0
  fi
  need_space "$need" "$DESC" || return 1
  wdir=$(item_workdir "$stem") || {
    err "cannot create a work directory"
    return 1
  }
  CUR_WORK=$wdir
  log "  verifying: $DESC"
  p_decompress_verify "$item" || {
    err "$DESC failed verification; not extracted"
    cleanup_partial
    return 1
  }
  log "  extracting ($kind)"
  p_decompress "$item" "$kind" "$wdir" "$stem" || {
    err "extraction failed: $DESC"
    cleanup_partial
    return 1
  }
  UNCOUNTED=0
  p_decompress_crosscheck "$item" "$kind" "$wdir" "$stem" || {
    cleanup_partial
    return 1
  }
  if ((UNCOUNTED)); then
    warn "$DESC is kept: it has subcode, which a cue cannot hold, or a file of the extracted cue has two sector sizes or a track of an unusual type, so nothing shows that all of it is there"
    local KEEP=1 # for all that this calls
  fi
  # Every output, not only the primary checked above: a CD also has a .bin.
  for f in "${DECOMP_OUTS[@]}"; do
    dst=$out_dir/${f##*/}
    [[ ! -e $dst ]] || {
      err "$DESC: ${dst#./} already exists; not extracted"
      cleanup_partial
      return 1
    }
  done
  # The first is the one whose presence tells the next run that this is done: it goes last.
  for f in "${DECOMP_OUTS[@]:1}" "${DECOMP_OUTS[0]}"; do
    dst=$out_dir/${f##*/}
    # Checked on disk, as in convert_and_publish: a skipped mv -n can exit 0.
    { mv -n -- "$f" "$dst" && [[ -f $dst && ! -e $f ]]; } || {
      err "could not place ${dst#./}"
      cleanup_partial
      return 1
    }
    log "  OK: ${dst#./} ($(human "$(file_size "$dst")"))"
  done
  # to disk before the compressed file is deleted, as in convert_and_publish
  sync -f -- "$out_dir/$primary_name" 2> /dev/null || sync 2> /dev/null || {
    err "could not sync ${primary_name} to disk; keeping $DESC"
    cleanup_partial
    return 1
  }
  rm -rf -- "${CUR_WORK:?}"
  CUR_WORK=
  if ((UNCOUNTED)); then write_src_sidecar "$out_dir/$primary_name" "$item"; fi # or the next run extracts it again
  m3u_unpass "$item" "$out_dir/$primary_name"
  remove_sources "$item" || return 1
  # A stale --flatten sidecar would let a later lift "prove" a duplicate against
  # a file that is gone.
  ((KEEP)) || rm -f -- "$(src_sidecar_of "$item")"
  ((KEEP)) || prune_empty_dirs "$(dirname -- "$item")"
  return 0
}

# Keeps a multi-disc set playable: an .m3u in the compressed file's directory
# that lists it by name has that line rewritten to the extracted primary (the
# cue for a CD, the iso otherwise). If --flatten moved the outputs, the playlist
# follows them (mv -n; a collision is warned, not overwritten). Under --keep it
# stays: the compressed file is still there.
m3u_unpass() { # $1 compressed file, $2 primary output (final path)
  ((KEEP)) && return 0
  local dir m3u tmp name=${1##*/} new=${2##*/} dst
  dir=$(dirname -- "$1")
  for m3u in "$dir"/*.m3u; do
    [[ -f $m3u ]] || continue
    tr -d '\r' < "$m3u" | grep -xF -- "$name" > /dev/null || continue
    tmp=$(mktemp) || return 0
    # by ENVIRON: awk -v reads a backslash as an escape
    if old=$name new=$new awk '{ cr = sub(/\r$/, "") ? "\r" : ""; print ($0 == ENVIRON["old"] ? ENVIRON["new"] : $0) cr }' "$m3u" > "$tmp" &&
      chmod --reference="$m3u" -- "$tmp" && mv -f -- "$tmp" "$m3u"; then
      log "  m3u: ${m3u#./} now lists ${new}"
    else
      rm -f -- "$tmp"
      warn "m3u: could not rewrite ${m3u#./}"
    fi
    dst=$(dirname -- "$2")/${m3u##*/}
    if [[ ! $m3u -ef $dst ]]; then
      if [[ -e $dst ]]; then
        warn "m3u: ${dst#./} already exists; leaving ${m3u#./} where it is"
      else mv -n -- "$m3u" "$dst" && log "  m3u: moved to ${dst#./}"; fi
    fi
  done
  return 0
}

process_item() { # $1 = loose image / sheet / kept file
  local item=$1 stem out wdir src_dir total sz f
  local -a srcs
  local DESC=${item#./}
  if in_list "$(ext_of "$item")" "${KEPT_EXTS[@]}"; then
    # the profile may know why this kind is kept; otherwise the generic reason
    if p_classify "$item" 2> /dev/null && [[ $ITEM_MODE == kept ]]; then
      log "KEPT ($KIND_LABEL, nothing to convert): $DESC"
    else
      log "KEPT (not a disc image, nothing to convert): $DESC"
    fi
    return 3
  fi
  stem=$(stem_of "$item")
  src_dir=$(dirname -- "$item")
  out=$(out_dir_for "$item")/$stem.$OUT_EXT
  usable_stem "$stem" || {
    err "unusable file name (no stem): $DESC"
    return 1
  }
  output_exists "$out" "$stem" && {
    if is_lifted "$item"; then
      local resolved
      source_set_of "$item"
      # `if out=$(...)` would clobber $out on the duplicate path, which prints
      # nothing.
      if resolved=$(resolve_collision "$out"); then
        out=$resolved # stem stays the SOURCE stem: sidecars and m3u sets key on it
        warn "$DESC: ${item##*/} exists at the top level with different content; writing ${out#./}"
      else
        drop_duplicate "$resolved" "$item" "${SRCSET[@]}"
        return
      fi
    else
      log "SKIP (output exists): $DESC"
      return 2
    fi
  }
  p_classify "$item" || {
    err "$DESC: not a recognizable ${CONSOLE} disc image"
    return 1
  }
  if [[ $ITEM_MODE == kept ]]; then
    log "KEPT ($KIND_LABEL, nothing to convert): $DESC"
    return 3
  fi
  platform_note "$DESC"
  p_companions "$item" || return 1
  srcs=("${COMPANIONS[@]}" "$item") # the sheet last (see source_set_of)
  total=0
  for f in "${srcs[@]}"; do
    if in_list "$(ext_of "$f")" "${SHEET_EXTS[@]}"; then continue; fi
    sz=$(file_size "$f") || {
      err "$DESC: missing companion ${f#./}"
      return 1
    }
    total=$((total + sz))
  done
  if ((DRY_RUN)); then
    ((total + EXTRA_SPACE > MAX_NEED)) && MAX_NEED=$((total + EXTRA_SPACE))
    DRY_OUTS+=("$out")
    PLANNED[$out]=$item
    if ((${#COMPANIONS[@]})); then
      log "DRY-RUN: $DESC (+${#COMPANIONS[@]} file(s)) -> ${out#./}  [$KIND_LABEL, $(human "$total")]"
    else
      log "DRY-RUN: $DESC -> ${out#./}  [$KIND_LABEL, $(human "$total")]"
    fi
    return 0
  fi
  need_space $((total + EXTRA_SPACE + 64 * 1024 * 1024)) "$DESC" || return 1
  wdir=$(item_workdir "$stem") || {
    err "cannot create work dir under $WORK"
    return 1
  }
  CUR_WORK=$wdir
  p_prepare "$item" "$wdir" || abandon_item "$DESC" || return 1
  convert_and_publish "$out" "$wdir" "$DESC" "$CONV_INPUT" "$CONV_MODE" "$CONV_EXPECT" || abandon_item "$DESC" || return 1
  if [[ -n $CUR_TMPCUE ]]; then
    rm -f -- "$CUR_TMPCUE"
    CUR_TMPCUE=
  fi
  finish_item "$out" "$total" "$stem" "$src_dir" "$src_dir" "${srcs[@]}"
}

# ---------------------------------------------------------------- main
# ══ --console auto ═══════════════════════════════════════════════════════════
# Every console with a verifiable signature has an `ident` that reads a file and
# prints the console name or nothing. auto tries them in IDENT_ORDER, specific
# signatures first, groups the files by console, and runs the ordinary
# single-console pass once per group. atari2600 and atari5200 have no signature,
# so they are absent and never guessed.
readonly -a IDENT_ORDER=(wii gamecube psp saturn dreamcast megacd ps1 ps2 3ds nds gba gb n64 atari7800 atari800)

# ── ISO 9660, just enough to find SYSTEM.CNF ─────────────────────────────────
# PS1 and PS2 discs both say PLAYSTATION in the PVD; SYSTEM.CNF tells them apart
# ("BOOT2 =" on PS2, "BOOT =" on PS1). The walk: the PVD's root directory record
# (offset 156: extent LBA at +2, size at +10, little-endian), that directory's
# records (name length at +32, name at +33) for SYSTEM.CNF;1, then its extent.
# Reads are per logical sector, because the data areas of a raw 2352-byte image
# are not contiguous. Disc size is no test: PS2 CD titles exist.
le32() { printf '%d' "$((0x${1:6:2}${1:4:2}${1:2:2}${1:0:2}))"; }
hex_to_text() {
  local h=$1 o='' i
  for ((i = 0; i < ${#h}; i += 2)); do o+="\\x${h:$i:2}"; done
  printf '%b' "$o"
}
iso_sector_read() { # $1 file, $2 lba, $3 data offset within sector, $4 sector size, $5 bytes -> hex
  hex_at "$1" $(($3 + $2 * $4)) "$5"
}
psx_boot_kind() { # $1 image -> prints ps1|ps2, or nothing
  local off0 ssz pvd rlba rsize dir i rec len nlen name flba fsize cnf
  detect_image "$1" partial 2> /dev/null || return 0
  if [[ $IMG_SECTOR != 2048 ]]; then
    if [[ $IMG_TRACKTYPE == MODE2/* ]]; then off0=24; else off0=16; fi
    ssz=$IMG_SECTOR
  else off0=0 ssz=2048; fi
  pvd=$(iso_sector_read "$1" 16 "$off0" "$ssz" 2048) || return 0
  rlba=$(le32 "${pvd:$((158 * 2)):8}")
  rsize=$(le32 "${pvd:$((166 * 2)):8}")
  ((rlba > 16 && rsize > 0 && rsize < 1048576)) || return 0
  dir=''
  for ((i = 0; i * 2048 < rsize; i++)); do dir+=$(iso_sector_read "$1" $((rlba + i)) "$off0" "$ssz" 2048); done
  i=0
  while ((i + 33 <= ${#dir} / 2)); do
    len=$((0x${dir:$((i * 2)):2}))
    if ((len == 0)); then
      i=$(((i / 2048 + 1) * 2048))
      continue
    fi # padding to the sector end
    nlen=$((0x${dir:$(((i + 32) * 2)):2}))
    if ((nlen <= 1)); then
      i=$((i + len))
      continue
    fi # "." and "..": names \x00 and \x01
    name=$(hex_to_text "${dir:$(((i + 33) * 2)):$((nlen * 2))}")
    if [[ ${name^^} == SYSTEM.CNF* ]]; then
      flba=$(le32 "${dir:$(((i + 2) * 2)):8}")
      fsize=$(le32 "${dir:$(((i + 10) * 2)):8}")
      ((fsize > 0 && fsize <= 2048)) || return 0
      cnf=$(hex_to_text "$(iso_sector_read "$1" "$flba" "$off0" "$ssz" "$fsize")")
      if [[ $cnf == *BOOT2* ]]; then printf ps2; elif [[ $cnf == *BOOT* ]]; then printf ps1; fi
      return 0
    fi
    i=$((i + len))
  done
  return 0
}

# ── the idents ────────────────────────────────────────────────────────────────
# A plain disc carries its magic word at 0x18 (Wii) or 0x1C (GameCube). An RVZ
# or WIA stores the disc's first 0x80 bytes uncompressed at 0x58: per Dolphin's
# WIABlob.h, after the 0x48-byte WIAHeader1 and the first four u32 of
# WIAHeader2. GCZ stores no disc header and is not identified this way.
_gc_wii_base() { # $1 file -> the offset of the disc header: 0, or 0x58 inside RVZ/WIA
  case $(hex_at "$1" 0 4) in 52565a01 | 57494101) printf 88 ;; *) printf 0 ;; esac
}
wii_ident() {
  local b
  b=$(_gc_wii_base "$1")
  [[ $(hex_at "$1" $((b + 24)) 4) == 5d1c9ea3 ]] && printf wii
  return 0
}
gamecube_ident() {
  local b
  b=$(_gc_wii_base "$1")
  [[ $(hex_at "$1" $((b + 28)) 4) == c2339f3d ]] && printf gamecube
  return 0
}
# The images to read for $1: itself, or the readable tracks of a sheet. All of
# them, because a GD-ROM carries its id on track 3.
declare -a IDENT_FILES=()
ident_files() {
  local f
  IDENT_FILES=("$1")
  case $(ext_of "$1") in cue | gdi | ccd | mds) ;; *) return 0 ;; esac
  sheet_refs "$1"
  IDENT_FILES=()
  for f in "${SHEET_REFS[@]}"; do
    if detect_image "$f" partial 2> /dev/null; then IDENT_FILES+=("$f"); fi
  done
}
_cd_ident() { # $1 the platform cd_platform_of names, $2 console to print
  local f
  for f in "${IDENT_FILES[@]}"; do
    [[ $(cd_platform_of "$f" partial 2> /dev/null) == "$1" ]] && {
      printf '%s' "$2"
      return 0
    }
  done
  return 0
}
_psx_ident() { # $1 ps1|ps2
  local f
  for f in "${IDENT_FILES[@]}"; do
    [[ $(cd_platform_of "$f" partial 2> /dev/null) == playstation && $(psx_boot_kind "$f") == "$1" ]] && {
      printf '%s' "$1"
      return 0
    }
  done
  return 0
}
saturn_ident() { _cd_ident saturn saturn; }
dreamcast_ident() { _cd_ident dreamcast dreamcast; }
megacd_ident() { _cd_ident megacd megacd; }
psp_ident() { _cd_ident psp psp; }
ps1_ident() { _psx_ident ps1; }
ps2_ident() { _psx_ident ps2; }
gb_ident() {
  [[ $(hex_at "$1" $((0x104)) 48) == "$GB_LOGO" ]] && printf gb
  return 0
}
gba_ident() {
  [[ $(hex_at "$1" 4 156) == "$GBA_LOGO" && $(hex_at "$1" $((0xB2)) 1) == 96 ]] && printf gba
  return 0
}
atari7800_ident() {
  [[ $(hex_at "$1" 1 9) == 415441524937383030 ]] && printf atari7800
  return 0
}
atari800_ident() {
  case $(ext_of "$1"):$(hex_at "$1" 0 4) in atr:9602* | car:43415254 | xex:ffff*) printf atari800 ;; esac
  return 0
}

identify_console() { # $1 file -> prints the console, or nothing
  local c r
  ident_files "$1"
  for c in "${IDENT_ORDER[@]}"; do
    r=$("${c}_ident" "$1" 2> /dev/null) || r=''
    [[ -n $r ]] && {
      printf '%s' "$r"
      return 0
    }
  done
  return 1
}

# Under --decompress only the toolchain matters, and the container's own magic
# names it. Each container maps to the base console of its chain.
identify_container() { # $1 file -> prints ps2|wii|gb, or nothing
  case $(hex_at "$1" 0 4) in
    4d436f6d) [[ $(hex_at "$1" 0 8) == 4d436f6d70724844 ]] && printf ps2 ;; # "MComprHD"
    52565a01 | 57494101 | 01c00bb1) printf wii ;;                           # RVZ, WIA, GCZ
    504b0304) printf gb ;;                                                  # zip
  esac
  return 0
}

auto_dispatch() { # $@ = every candidate file
  local f c i AUTO=1
  local -A seen=()
  local -a unknown=() order=() files=() con=() # files[i] was identified as con[i]
  if [[ $MODE == compress ]]; then
    claim_tracks "$@"
    if [[ -n $SINGLE_FILE && -n ${OWNER[$1]:-} ]]; then
      log "$SINGLE_FILE is referenced by ${OWNER[$1]#./}; converting through it"
      set -- "${OWNER[$1]}"
    fi
  fi
  log "=== console=auto: identifying ${#} file(s) by $([[ $MODE == decompress ]] && printf container || printf signature)"
  for f in "$@"; do
    [[ -f $f ]] || continue
    # the script's own files are never candidates, in any mode
    [[ ${f##*/} == "$LOG_NAME" || ${f##*/} == .compressman.lock ]] && continue # by NAME: a nested run leaves its own log
    [[ $(ext_of "$f") == m3u ]] && continue                                    # a playlist this script (or the user) wrote: not a game
    [[ -n ${OWNER[$f]:-} ]] && {                                               # reached through its sheet
      note_owned "$f"
      continue
    }
    if [[ $MODE == decompress ]]; then c=$(identify_container "$f"); else c=$(identify_console "$f") || c=''; fi
    case $MODE:$(ext_of "$f") in
      compress:cue | compress:gdi | compress:ccd | compress:mds)
        # These consoles take no sheets, so the image goes in the sheet's place.
        sheet_refs "$f"
        if ((${#SHEET_REFS[@]} == 1)) && [[ ${SHEET_REFS[0],,} == *.iso ]]; then
          i=$(identify_console "${SHEET_REFS[0]}") || i=''
          [[ $i == @(psp|wii|gamecube) ]] && c=$i f=${SHEET_REFS[0]}
        fi
        ;;
    esac
    if [[ -n $c ]]; then
      [[ -n ${seen[$c]:-} ]] || order+=("$c")
      seen[$c]=1
      files+=("$f") con+=("$c")
    else
      unknown+=("$f")
    fi
  done
  for c in "${order[@]}"; do
    local -a grp=()
    for i in "${!files[@]}"; do [[ ${con[i]} == "$c" ]] && grp+=("${files[i]}"); done
    # A validate-only console's preflight would die, and one .nds must not end a
    # run that has PS2 discs to convert.
    if [[ ${PROFILE_CHAIN[$c]} == *nocompress* ]]; then
      log "=== auto: ${#grp[@]} file(s) identified as $c, which is validate-only; left alone:"
      for f in "${grp[@]}"; do log "    ${f#./}"; done
      continue
    fi
    log "=== auto: ${#grp[@]} file(s) identified as $c"
    CONSOLE=$c
    DRY_OUTS=()
    run_console_pass "${grp[@]}"
  done
  if ((${#unknown[@]})); then
    log "=== auto: ${#unknown[@]} file(s) matched no signature and were left alone:"
    for f in "${unknown[@]}"; do log "    ${f#./}"; done
  fi
  CONSOLE=auto
}

# ══ --validate ═══════════════════════════════════════════════════════════════
# Report only: nothing is written or deleted, no lock is taken, no log file is
# touched. Files are identified by the idents auto uses. Compressed inputs are
# opened just far enough to reach the signature:
#   .chd            chdman extractraw of the first MiB into a scratch file: the
#                   PVD is at sector 16 and SYSTEM.CNF early in the tree
#   .rvz .wia       the disc header stored at 0x58 (_gc_wii_base). Not
#                   `dolphin-tool header`, whose "Title ID" line is missing for
#                   a disc without a parseable partition table
#   .gcz            stores no disc header, and is reported as such
#   .zip .7z .rar   the first member is peeked and identified as a plain file
declare -A MAGIC_LABEL=(
  [ps1]='PLAYSTATION + BOOT' [ps2]='PLAYSTATION + BOOT2' [saturn]='SEGA SEGASATURN'
  [dreamcast]='SEGA SEGAKATANA' [megacd]='SEGADISCSYSTEM' [psp]='PSP GAME'
  [wii]='5D1C9EA3 @ 0x18' [gamecube]='C2339F3D @ 0x1C'
  [gb]='Nintendo logo @ 0x104' [gba]='Nintendo logo @ 0x04'
  [atari7800]='ATARI7800 @ 0x01' [atari800]='96 02 | CART | FF FF'
  [n64]='80371240 | 37804012 | 40123780' [nds]='Nintendo logo @ 0xC0 + CF56' [3ds]='NCSD @ 0x100'
  ['ps1|ps2']='PLAYSTATION (SYSTEM.CNF not readable)'
)
# ── the DAT column: one igir run, joined by path ─────────────────────────────
# igir's report is a CSV (DAT Name,Game Name,Status,ROM Files,...) with one row
# per file it scanned (FOUND or UNUSED, ROM Files an absolute path) and one per
# DAT game it did not find (MISSING, no path). It hashes inside zips, CHDs and
# RVZs with its own readers. Game names are quoted when they contain commas, so
# the parse is gawk with FPAT, never a split on commas. Without --disable-cache
# igir leaves igir.cache in $HOME.
declare -A DAT_STATUS=()
dat_scan() { # fills DAT_STATUS[absolute path] = found|unused
  local tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/compressman-igir.XXXXXX") || return 0
  if ! igir report --dat "$DAT_PATH" --input . --report-output "$tmp" --disable-cache > /dev/null 2>&1; then
    rm -f -- "$tmp"
    warn "igir report failed; the DAT column is empty"
    return 0
  fi
  local st path
  while IFS=$'\t' read -r st path; do
    [[ -n $path ]] || continue
    case $st in FOUND) DAT_STATUS[$path]=found ;; UNUSED) DAT_STATUS[$path]=unused ;; esac
  done < <(gawk -v FPAT='([^,]*)|("([^"]|"")*")' -v OFS='\t' 'NR > 1 { s = $3; p = $4; gsub(/^"|"$/, "", s); gsub(/^"|"$/, "", p); gsub(/""/, "\"", p); print s, p }' "$tmp")
  rm -f -- "$tmp"
}
dat_status_of() { # $1 file (relative) -> found|unused|-
  local abs
  abs=$(realpath -- "$1" 2> /dev/null) || abs=$PWD/${1#./}
  printf '%s' "${DAT_STATUS[$abs]:-${DAT_STATUS[$PWD / ${1#./}]:--}}"
}

# identify_console, plus one fallback: a disc whose PVD says PLAYSTATION but
# whose SYSTEM.CNF could not be read is reported as "ps1|ps2". auto keeps
# refusing it, because converting it would mean guessing the generation.
validate_identify() { # $1 file -> prints console, "ps1|ps2", or nothing
  local c
  c=$(identify_console "$1") && {
    printf '%s' "$c"
    return 0
  }
  [[ $(cd_platform_of "$1" partial 2> /dev/null) == playstation ]] && printf 'ps1|ps2'
  return 0
}
V_CONSOLE='' V_MAGIC='' V_VIA=''
validate_one() { # $1 file -> V_CONSOLE (or -), V_MAGIC, V_VIA (how it was reached)
  local f=$1 tmp c='' # c='' not `c`: a declared-but-unassigned local is UNBOUND under set -u
  V_CONSOLE='-' V_MAGIC='' V_VIA=''
  case $(ext_of "$f") in
    chd)
      V_VIA=chd
      tmp=$(mktemp "${TMPDIR:-/tmp}/compressman-validate.XXXXXX") || return 0
      # chdman refuses a length past the CHD's logical size, so a small
      # disc is read whole and a large one to its first MiB.
      local want=$((1024 * 1024)) have
      have=$(chdman_decompress_size "$f")
      have=${have:-0}
      ((have > 0 && have < want)) && want=$have
      if chdman extractraw -i "$f" -o "$tmp" -isb 0 -ib "$want" -f > /dev/null 2>&1; then
        c=$(validate_identify "$tmp")
      else
        V_MAGIC='(chdman could not read it)'
      fi
      rm -f -- "$tmp"
      ;;
    gcz)
      # stores no disc header: nothing to read without decompressing
      V_VIA=gcz
      c=''
      V_MAGIC='GCZ (no readable disc header)'
      ;;
    zip | 7z | rar)
      V_VIA=archive
      local members primary size
      if members=$(archive_list "$f" 2> /dev/null) && primary=${members%%$'\n'*} && [[ -n $primary ]]; then
        tmp=$(mktemp "${TMPDIR:-/tmp}/compressman-validate.XXXXXX") || return 0
        # A short member is fine here, so archive_peek's status is ignored.
        archive_peek "$f" "$primary" "$tmp" 0 $((1024 * 1024)) 2> /dev/null || :
        c=$(validate_identify "$tmp")
        rm -f -- "$tmp"
      else
        c=''
        V_MAGIC='(archive could not be listed)'
      fi
      ;;
    *)
      c=$(validate_identify "$f")
      ;;
  esac
  if [[ -n $c ]]; then
    V_CONSOLE=$c
    [[ -n $V_MAGIC && $V_VIA != chd && $V_VIA != archive ]] || V_MAGIC=${MAGIC_LABEL[$c]}
  elif [[ -z $V_MAGIC ]]; then
    local h
    h=$(hex_at "$f" 0 8)
    V_MAGIC="${h:0:16}"
    [[ -n $V_MAGIC ]] || V_MAGIC='(empty)'
  fi
}
validate_dispatch() { # $@ = every candidate file
  local f expect=$CONSOLE matches n=0 nmatch=0 nother=0 nunknown=0 nosig=''
  local -a rows=()
  # The expected console's preflight supplies its extensions. It also logs: main
  # sets LOGFILE to /dev/null for this mode, and its stdout is dropped here.
  [[ -v PROFILE_CHAIN[$expect] && $expect != auto ]] && "${expect}_preflight" > /dev/null 2>&1
  [[ $expect == atari2600 || $expect == atari5200 ]] && nosig=1
  local dat='' nfound=0 nunused=0
  [[ -n $DAT_PATH ]] && dat_scan
  for f in "$@"; do
    [[ -f $f ]] || continue
    [[ ${f##*/} == "$LOG_NAME" || ${f##*/} == .compressman.lock ]] && continue # by NAME: a nested run leaves its own log
    [[ $(ext_of "$f") == m3u ]] && continue                                    # a playlist is not a game and would only count as unrecognised
    # the DAT(s) themselves, when they sit inside the scanned tree, are not games either
    [[ -n $DAT_PATH && $(realpath -- "$f" 2> /dev/null) == "$DAT_PATH"* ]] && continue
    case $(ext_of "$f") in bin | img) [[ -e ${f%.*}.cue ]] && continue ;; esac
    validate_one "$f"
    if [[ -n $nosig ]]; then
      matches='-'
      V_MAGIC='(no signature for this console)'
    elif [[ $V_CONSOLE == - ]]; then
      # Not `((x++))`: it is false when x was 0, which ends the script under set
      # -e.
      matches=false
      nunknown=$((nunknown + 1))
    elif [[ $expect == auto || $V_CONSOLE == "$expect" || ($V_CONSOLE == 'ps1|ps2' && ($expect == ps1 || $expect == ps2)) ]]; then
      matches=true
      nmatch=$((nmatch + 1))
    else
      matches=false
      nother=$((nother + 1))
    fi
    n=$((n + 1))
    if [[ -n $DAT_PATH ]]; then
      dat=$(dat_status_of "$f")
      case $dat in found) nfound=$((nfound + 1)) ;; unused) nunused=$((nunused + 1)) ;; esac
      rows+=("${f#./}"$'\t'"$V_MAGIC"$'\t'"$V_CONSOLE"$'\t'"$matches"$'\t'"$dat")
    else
      rows+=("${f#./}"$'\t'"$V_MAGIC"$'\t'"$V_CONSOLE"$'\t'"$matches")
    fi
  done
  validate_print "${rows[@]}"
  # In CSV mode stdout must stay pure CSV, so the summary goes to stderr.
  [[ $OUTPUT_FORMAT == csv ]] && exec 1>&2
  if [[ -n $nosig ]]; then
    printf -- '--\n%d file(s): --console %s has no signature; nothing can be verified by content' "$n" "$expect"
  else
    printf -- '--\n%d file(s): %d match, %d other known console, %d unrecognized' "$n" "$nmatch" "$nother" "$nunknown"
  fi
  [[ -n $DAT_PATH ]] && printf '; DAT: %d found, %d unused, %d not reported' "$nfound" "$nunused" "$((n - nfound - nunused))"
  printf '\n'
}
csv_field() {
  local v=${1//\"/\"\"}
  printf '"%s"' "$v"
}                  # RFC 4180: always quoted, inner quotes doubled
validate_print() { # $@ = rows, tab-separated: file, magic, console, matches [, dat]
  local r a b c d e
  local -a hdr=(File Magic Console Matches)
  [[ -n $DAT_PATH ]] && hdr+=(DAT)
  if [[ $OUTPUT_FORMAT == csv ]]; then
    local -a q=() line
    for c in "${hdr[@]}"; do q+=("$(csv_field "$c")"); done
    (
      IFS=,
      printf '%s\n' "${q[*]}"
    )
    for r in "$@"; do
      IFS=$'\t' read -r a b c d e <<< "$r"
      line=("$(csv_field "$a")" "$(csv_field "$b")" "$(csv_field "$c")" "$(csv_field "$d")")
      [[ -n $DAT_PATH ]] && line+=("$(csv_field "$e")")
      (
        IFS=,
        printf '%s\n' "${line[*]}"
      )
    done
    return 0
  fi
  local wf=4 wm=5 wc=7 wd=7
  for r in "$@"; do
    IFS=$'\t' read -r a b c d e <<< "$r"
    ((${#a} > wf)) && wf=${#a}
    ((${#b} > wm)) && wm=${#b}
    ((${#c} > wc)) && wc=${#c}
  done
  if [[ -n $DAT_PATH ]]; then
    printf '%-*s  %-*s  %-*s  %-*s  %s\n' "$wf" File "$wm" Magic "$wc" Console "$wd" Matches DAT
    for r in "$@"; do
      IFS=$'\t' read -r a b c d e <<< "$r"
      printf '%-*s  %-*s  %-*s  %-*s  %s\n' "$wf" "$a" "$wm" "$b" "$wc" "$c" "$wd" "$d" "$e"
    done
  else
    printf '%-*s  %-*s  %-*s  %s\n' "$wf" File "$wm" Magic "$wc" Console Matches
    for r in "$@"; do
      IFS=$'\t' read -r a b c d <<< "$r"
      printf '%-*s  %-*s  %-*s  %s\n' "$wf" "$a" "$wm" "$b" "$wc" "$c" "$d"
    done
  fi
}

# ── one console's pass over a list of files ──────────────────────────────────
# Everything from preflight to the m3u pass. main() calls it once for a fixed
# --console, or once per console group for auto, because preflight sets run-wide
# state (extensions, tool version, codec settings, PLATFORM_EXPECT) that the
# whole item loop reads. The counters accumulate across passes.
run_console_pass() { # $@ = candidate files (already collected)
  local -a cands=("$@") archives=() sheets=() images=() kept=() items=()
  local f e
  p_preflight
  if ((M3U && ! M3U_OK)); then
    ((AUTO)) || die "--m3u is not applicable to --console $CONSOLE: its emulators take no .m3u playlist (Dolphin has its own disc change)"
    log "=== --m3u does not apply to $CONSOLE; no playlists for it"
    local M3U=0
  fi
  log "=== mode=$MODE console=$CONSOLE tool=$TOOL_VERSION emulator=${EMULATOR:-none} keep=$KEEP recursive=$RECURSIVE flatten=$FLATTEN m3u=$M3U dry_run=$DRY_RUN"
  ((${#SIDECAR_EXTS[@]})) && log "=== sidecar files kept and placed next to the output: ${SIDECAR_EXTS[*]}"
  ((DRY_RUN)) && log "=== DRY RUN: nothing will be written or deleted"

  # collect candidates: everything at the top level, then (with -r) nested files.
  # Top-level files are listed before nested ones so that, on a name collision under
  # --flatten, the top-level source is the one that gets converted.
  if [[ $MODE == compress ]]; then
    claim_tracks "${cands[@]}"
    # An image named directly may belong to a sheet beside it (Game.bin next to
    # Game.cue), which is no candidate here: convert through the sheet.
    f=${cands[0]:-}
    if [[ -n $SINGLE_FILE && -n $f && -n ${OWNER[$f]:-} ]]; then
      in_list "$(ext_of "${OWNER[$f]}")" "${SHEET_EXTS[@]}" ||
        die "$SINGLE_FILE belongs to ${OWNER[$f]#./}, which --console $CONSOLE does not take"
      log "$SINGLE_FILE is referenced by ${OWNER[$f]#./}; converting through it"
      cands=("${OWNER[$f]}")
    fi
  fi
  for f in "${cands[@]}"; do
    [[ -f $f ]] || continue
    # A file already in the target format is not a candidate: for the zip
    # consoles it would otherwise be opened as an archive and repacked.
    [[ $(ext_of "$f") == "$OUT_EXT" ]] && continue
    if is_archive "$f"; then
      archives+=("$f")
      need_tool[$(archive_kind "$f")]=1
      continue
    fi
    e=$(ext_of "$f")
    if in_list "$e" "${SHEET_EXTS[@]}"; then
      sheets+=("$f")
    elif [[ -n ${OWNER[$f]:-} ]]; then
      note_owned "$f"
    elif in_list "$e" "${ITEM_EXTS[@]}"; then
      images+=("$f")
    elif in_list "$e" "${KEPT_EXTS[@]}"; then
      kept+=("$f")
    fi
  done
  if [[ $MODE == decompress ]]; then
    # The only candidates are files with the toolchain's own output extension. A
    # compressed file inside an archive is out of scope.
    items=()
    archives=()
    sheets=()
    images=()
    kept=()
    for f in "${cands[@]}"; do
      [[ -f $f && $(ext_of "$f") == "$OUT_EXT" ]] && items+=("dec|$f")
    done
  else
    for f in "${!need_tool[@]}"; do archive_tool_check "$f"; done
    for f in "${archives[@]}"; do items+=("arc|$f"); done
    for f in "${sheets[@]}"; do items+=("item|$f"); done
    for f in "${images[@]}"; do items+=("item|$f"); done
  fi
  for f in "${kept[@]}"; do items+=("item|$f"); done

  if ((${#items[@]})); then
    log "=== ${#items[@]} candidate item(s) found"
  else
    local where=$PWD
    ((RECURSIVE)) && where="$PWD (searched recursively)"
    if [[ $MODE == decompress ]]; then
      log "nothing to do: no $OUT_EXT files in $where"
    else log "nothing to do: no archives or ${ITEM_EXTS[*]} ${SHEET_EXTS[*]} files in $where"; fi
  fi

  local item kind path i=0 rc
  for item in "${items[@]}"; do
    kind=${item%%|*}
    path=${item#*|}
    i=$((i + 1))
    [[ -f $path ]] || {
      log "SKIP (gone): ${path#./}"
      SKIPPED_ITEMS+=("$path")
      continue
    }
    if ((! DRY_RUN)); then
      ((i > 1)) && blank
      log "[$i/${#items[@]}] ${path#./}"
    fi
    rc=0
    case $kind in
      arc) process_archive "$path" || rc=$? ;;
      item) process_item "$path" || rc=$? ;;
      dec) process_decompress_item "$path" || rc=$? ;;
    esac
    case $rc in
      0) OK_ITEMS+=("$path") ;;
      2) SKIPPED_ITEMS+=("$path") ;;
      4) DUP_ITEMS+=("$path") ;;
      3) KEPT_ITEMS+=("$path") ;;
      *)
        FAILED_ITEMS+=("$path")
        err "FAILED: ${path#./} (sources kept)"
        ;;
    esac
  done

  if ((M3U)); then
    ((DRY_RUN)) || blank
    m3u_pass
  fi
}

main() {
  while (($#)); do
    case $1 in
      -n | --dry-run) DRY_RUN=1 ;;
      -k | --keep) KEEP=1 ;;
      -r | --recursive) RECURSIVE=1 ;;
      --flatten | --unnest) FLATTEN=1 ;;
      --m3u) M3U=1 ;;
      -h | --help) usage ;;
      --console)
        (($# >= 2)) || die "$1 needs an argument (ps2|wii)"
        CONSOLE=$2
        shift
        ;;
      --console=*) CONSOLE=${1#--console=} ;;
      --emulator)
        (($# >= 2)) || die "$1 needs an argument"
        EMULATOR=$(lc "$2")
        shift
        ;;
      --emulator=*) EMULATOR=$(lc "${1#--emulator=}") ;;
      # two modes on one command line contradict each other; the last one
      # must not silently win
      --decompress)
        [[ $MODE == compress || $MODE == decompress ]] || die "--decompress and --validate cannot be combined"
        MODE=decompress
        ;;
      --validate)
        [[ $MODE == compress || $MODE == validate ]] || die "--decompress and --validate cannot be combined"
        MODE=validate
        ;;
      --output-format)
        (($# >= 2)) || die "$1 needs an argument"
        OUTPUT_FORMAT=$(lc "$2")
        shift
        ;;
      --output-format=*) OUTPUT_FORMAT=$(lc "${1#--output-format=}") ;;
      --dat-path)
        (($# >= 2)) || die "$1 needs an argument"
        DAT_PATH=$2
        shift
        ;;
      --dat-path=*) DAT_PATH=${1#--dat-path=} ;;
      -p | --path)
        (($# >= 2)) || die "$1 needs a directory or file argument"
        TARGET_DIR=$2
        shift
        ;;
      --path=*) TARGET_DIR=${1#--path=} ;;
      --)
        shift
        (($# == 0)) || die "unexpected argument: $1"
        break
        ;;
      *) die "unknown argument: $1 (try --help)" ;;
    esac
    shift
  done
  CONSOLE=$(lc "$CONSOLE")
  # Aliases first; then PROFILE_CHAIN is the one list of consoles, and the
  # messages below are built from it.
  case $CONSOLE in
    dc) CONSOLE=dreamcast ;;
    gc) CONSOLE=gamecube ;;
  esac
  local consoles
  consoles=$(printf '%s\n' "${!PROFILE_CHAIN[@]}" | sort | tr '\n' ' ')
  consoles=${consoles% }
  [[ -n $CONSOLE ]] || die "--console is required (auto, ${consoles// /, })"
  [[ $CONSOLE == auto || -v PROFILE_CHAIN[$CONSOLE] ]] || die "unknown console: $CONSOLE (auto, ${consoles// /, })"
  # A hint tunes settings within a console, and the console is what auto
  # derives.
  [[ $CONSOLE == auto && -n $EMULATOR ]] && die "--emulator cannot be combined with --console auto"
  local -a known=()
  [[ $CONSOLE == auto ]] || read -ra known <<< "${EMULATORS[$CONSOLE]}"
  if [[ -n $EMULATOR ]] && ! in_list "$EMULATOR" "${known[@]}"; then
    die "--emulator $EMULATOR is not a $CONSOLE emulator this script knows (${EMULATORS[$CONSOLE]// /, })"
  fi
  if [[ $MODE == validate ]]; then
    ((DRY_RUN)) && die "--validate is already read-only; --dry-run does not apply"
    ((KEEP)) && die "--validate deletes nothing; --keep does not apply"
    ((FLATTEN)) && die "--validate writes nothing; --flatten does not apply"
    case $OUTPUT_FORMAT in table | csv) ;; *) die "--output-format must be table or csv" ;; esac
    if [[ -n $DAT_PATH ]]; then
      [[ -e $DAT_PATH ]] || die "--dat-path: no such file or directory: $DAT_PATH"
      command -v igir > /dev/null 2>&1 || die "--dat-path needs igir in PATH"
      DAT_PATH=$(realpath -- "$DAT_PATH") # the scan runs after chdir into --path
    fi
  elif [[ $OUTPUT_FORMAT != table ]]; then
    die "--output-format only applies to --validate"
  elif [[ -n $DAT_PATH ]]; then
    die "--dat-path only applies to --validate"
  fi
  if ((FLATTEN && ! RECURSIVE)); then die "--flatten only makes sense together with --recursive"; fi
  [[ -n $TARGET_DIR ]] || die "--path needs a non-empty path"
  # --path FILE: one candidate. The script still enters the file's directory, so
  # companions, sidecars, the lock and the log land where they always do.
  # --recursive and --flatten are dropped with a warning rather than refused,
  # because the intent is clear.
  if [[ -f $TARGET_DIR ]]; then
    SINGLE_FILE=$(basename -- "$TARGET_DIR")
    TARGET_DIR=$(dirname -- "$TARGET_DIR")
    if ((RECURSIVE || FLATTEN)); then
      warn "--recursive/--flatten ignored: --path names a single file"
      RECURSIVE=0 FLATTEN=0
    fi
  elif [[ ! -d $TARGET_DIR ]]; then
    die "not a file or directory: $TARGET_DIR"
  fi
  # Everything below works with paths relative to the games directory.
  cd -- "$TARGET_DIR" || die "cannot enter directory: $TARGET_DIR"

  # preflight
  local t
  for t in flock stat df od tee numfmt find sort; do
    command -v "$t" > /dev/null 2>&1 || die "required tool not found in PATH: $t"
  done
  ((BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 3))) || die "bash >= 4.3 required"
  [[ -w . && -x . ]] || die "games directory is not writable: $PWD"
  bytes_free > /dev/null 2>&1 || die "'df --output=avail' is not supported here (GNU coreutils required)"

  [[ $MODE == validate ]] && LOGFILE=/dev/null # report only: no log file, ever
  if [[ $MODE != validate ]]; then
    exec 9>> "$LOCK" || die "cannot open lock file $LOCK"
    flock -n 9 || die "another $SCRIPT_NAME is already running in this directory"
    ((DRY_RUN)) || mkdir -p -- "$WORK" || die "cannot create $WORK"
    log "=== $SCRIPT_NAME v$VERSION starting in $PWD"
  fi
  local -a cands
  local f
  if [[ -n $SINGLE_FILE ]]; then
    cands=("./$SINGLE_FILE")
  else
    cands=(./*)
  fi
  if ((RECURSIVE)); then
    # find: never follows symlinks, prunes hidden dirs. An unreadable
    # subdirectory (e.g. a root-owned lost+found) is reported and makes the exit
    # status non-zero, but does not abort the run.
    local list errs
    list=$(mktemp) || die "cannot create a temporary file"
    errs=$(mktemp) || die "cannot create a temporary file"
    if ! find . \( -name '.?*' -prune \) -o -type f -path './*/*' -print0 2> "$errs" | sort -z > "$list"; then
      SCAN_ERRORS=$(grep -c . "$errs" || :)
      warn "some subdirectories could not be scanned ($SCAN_ERRORS error(s)); they are skipped:"
      sed 's/^/    | /' "$errs" >&2
    fi
    rm -f -- "$errs"
    while IFS= read -r -d '' f; do cands+=("$f"); done < "$list"
    rm -f -- "$list"
  fi
  local -A need_tool=()

  if [[ $MODE == validate ]]; then
    validate_dispatch "${cands[@]}"
    exit 0
  elif [[ $CONSOLE == auto ]]; then
    auto_dispatch "${cands[@]}"
  else
    run_console_pass "${cands[@]}"
  fi
  local elapsed=$(($(date +%s) - START_TS)) dup=removed
  ((KEEP || DRY_RUN)) && dup=kept
  ((DRY_RUN)) || blank
  if ((DRY_RUN)); then
    log "=== dry-run: largest single-item peak space need ~$(human "$MAX_NEED"); free now: $(human "$(bytes_free)") (space is reclaimed as each source is deleted)"
  fi
  log "=== done in $((elapsed / 60))m$((elapsed % 60))s: ${#OK_ITEMS[@]} ok, ${#FAILED_ITEMS[@]} failed, ${#SKIPPED_ITEMS[@]} skipped, ${#KEPT_ITEMS[@]} kept${DUP_ITEMS[*]:+, ${#DUP_ITEMS[@]} duplicate(s) $dup}, $(human "$(bytes_free)") free"
  if ((${#DUP_ITEMS[@]})); then
    log "=== duplicates (a lifted source identical to one already converted; source $dup):"
    for f in "${DUP_ITEMS[@]}"; do log "    $f"; done
  fi
  if ((${#SKIPPED_ITEMS[@]})); then
    log "=== skipped (an output with that name already existed, or the file vanished; sources were NOT deleted):"
    for f in "${SKIPPED_ITEMS[@]}"; do log "    ${f#./}"; done
  fi
  if ((${#KEPT_ITEMS[@]})); then
    log "=== kept as-is (not disc images, e.g. .wad installers):"
    for f in "${KEPT_ITEMS[@]}"; do log "    ${f#./}"; done
  fi
  if ((${#FAILED_ITEMS[@]})); then
    err "=== FAILED items (sources kept; converter output is in $LOGFILE):"
    for f in "${FAILED_ITEMS[@]}"; do err "    ${f#./}"; done
    return 1
  fi
  if ((SCAN_ERRORS)); then
    err "=== $SCAN_ERRORS subdirectory scan error(s): some folders were not searched (see above)"
    return 1
  fi
  if ((M3U_ERRORS)); then
    err "=== $M3U_ERRORS error(s) while grouping multi-disc sets (see above)"
    return 1
  fi
  return 0
}

main "$@"
