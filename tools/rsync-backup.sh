#!/usr/bin/env bash
#
# rsync-backup — mirror a fixed set of paths into a backup directory.
#
# This script deletes files by design: the target is made to match the sources.
# The guards below exist because a mis-aimed `rsync --delete` destroys somebody
# else's data. The reasoning is in docs/rsync-backup.md.
#
# rsync(1): --delete "tells rsync to delete extraneous files from the receiving
# side (ones that aren't on the sending side), but only for the directories that
# are being synchronized". So syncing ~/Documents into <target>/Documents can
# delete inside <target>/Documents and nowhere else.
#
# Extraneous top-level entries are therefore reported, and removed only under
# --prune: with --target one level too high, /media/x/stick rather than
# /media/x/stick/backup, --prune deletes everything else on the stick.

set -euo pipefail
shopt -s inherit_errexit

readonly PROGRAM=rsync-backup

# Each is skipped with a warning if absent. ${HOME:-} because set -u would
# otherwise abort here even when --paths makes the defaults irrelevant; an empty
# HOME is caught in main.
readonly DEFAULT_PATHS=(
  "${HOME:-}/Documents"
  "${HOME:-}/code"
  "${HOME:-}/Music"
  "${HOME:-}/Videos"
  "${HOME:-}/.dotfiles"
  "${HOME:-}/Audios"
)

# Two lists, combined at the end, so the result does not depend on argument
# order: --paths says what the base list is, --extra-paths what to add to it.
declare -a BASE_PATHS=()
declare -a EXTRA_PATHS=()
declare -a EXCLUDES=()
declare -a PATHS=()
target=""
dry_run=0
prune=0
allow_empty=0
verbose=0
exclude_caches=0
worst=0
interrupted=0
signal_number=0

usage() {
  cat << EOF
$PROGRAM — mirror a set of paths into a backup directory.

Usage: $PROGRAM --target DIR [options]

  -t, --target DIR       where the backup goes. Created if absent. Required.
  -p, --paths PATH       a path to back up. Any use replaces the default list;
                         repeat the flag to name more than one.
  -e, --extra-paths PATH add a path to the list, whatever the list turns out to
                         be -- the defaults, or whatever --paths named.
                         Repeatable, and independent of flag order.
  -n, --dry-run          show what rsync would do and change nothing.
  -v, --verbose          list every file rsync transfers, with human-readable
                         sizes. --dry-run already itemises what it would do.
      --exclude PATTERN  skip anything matching PATTERN. Repeatable. Passed to
                         rsync unchanged, so a pattern without a slash matches
                         at any depth and a leading slash anchors it to the
                         source. No short form on purpose: rsync's own -x means
                         something else this script never does.
                         An exclusion is authoritative for the TARGET too: a
                         copy an earlier run made is removed. The first run
                         after adding one can delete a great deal, so preview
                         it with --dry-run. Patterns apply to a pair's CONTENTS
                         and cannot remove the pair itself -- to stop backing a
                         path up, drop it from --paths.
      --exclude-caches   skip directories holding a valid CACHEDIR.TAG, the
                         Cache Directory Tagging Specification. Evidence, not a
                         name: cargo writes one into target/. .gitignore is
                         deliberately NOT consulted -- it hides .env files and
                         credentials, which a backup wants most.
      --allow-empty      sync a source directory that is empty even though its
                         backup is not. Off: an empty source is usually an
                         unmounted one, and syncing it deletes the backup.
      --prune            also delete target entries that match no source. OFF
                         by default; read the note at the top of this file
                         before using it.
  -h, --help             this text.

Every long option THAT TAKES A VALUE also accepts --option=value, and every
short option that takes one accepts -o value and -o=value. The switches --
--dry-run, --verbose, --exclude-caches, --prune, --allow-empty -- take no
value and refuse one, so --prune=yes is an error rather than a synonym.

A bare -- ends option parsing, but no positional arguments are accepted after
it: every path goes through --paths or --extra-paths.

Exit status: 0 all pairs handled; 1 a pair failed or was refused; 2 the run
was rejected before anything was touched (bad usage, or an unsafe target);
130 or 143 interrupted by SIGINT or SIGTERM, which stops the run rather than
skipping one path, and suppresses --prune.

Default paths (skipped with a warning if missing):
$(printf '  %s\n' "${DEFAULT_PATHS[@]}")

Each source is mirrored to <target>/NAME, where NAME is the last component of
the source AFTER symlinks are resolved -- so a --paths ~/Music that links to
/mnt/media/audio pairs into <target>/audio. Deletion is scoped to that one
directory: rsync's --delete acts "only for the directories that are being
synchronized".
EOF
}

warn() { printf '%s: warning: %s\n' "$PROGRAM" "$*" >&2; }

# Cancelling must stop the run, not one pair: rsync exits 20 on Ctrl+C, and the
# loop would otherwise take that for a failed pair, go on to the next, and let
# --prune run at the end.
#
# The handler only records the fact, because rsync unwinds safely: with
# --delete-delay an interrupted run has deleted nothing, and without --partial
# the partly-written file is removed.
on_signal() {
  signal_number=$1
  interrupted=1
  # rsync may have left the cursor mid-line.
  note ""
  warn "interrupted by SIG$2 -- starting no further pairs"
}
trap 'on_signal 2 INT' INT
trap 'on_signal 15 TERM' TERM
trap 'on_signal 1 HUP' HUP

# To test the handler, run `set -m` in the test shell and signal the script's
# own process group: without job control, `&` starts it with SIGINT ignored,
# which bash cannot trap (docs/rsync-backup.md).
note() { printf '%s\n' "$*"; }
die() {
  printf '%s: error: %s\n' "$PROGRAM" "$*" >&2
  exit 2
}

# $(...) drops it, and the backup would be another directory's. readlink adds one.
refuse_newline() {
  [[ $(
    readlink -m -- "$1"
    printf x
  ) != *$'\n\nx' ]] || die "a name that ends in a newline is not supported: $1"
}

# Lists are built by repeating the flag and never split: a filename may contain
# any byte except NUL and '/'. --paths a,b passes one path whose name contains a
# comma.
add_path() {
  local mode=$1 flag=$2 value=$3
  [ -n "$value" ] || die "$flag was given an empty value"
  refuse_newline "$value"
  case "$mode" in
    base) BASE_PATHS+=("$value") ;;
    extra) EXTRA_PATHS+=("$value") ;;
  esac
}

# A catch-all would empty this pair's backup, because exclusions delete. There
# is no --include here that could make it the first half of a whitelist.
add_exclude() {
  local pattern=$1
  [ -n "$pattern" ] || die "--exclude was given an empty value"
  if [[ $pattern =~ ^(\.?/)*\.?$ || $pattern =~ ^(\.?/|\*\*+/)*[*?]*\*[*?]*$ ]]; then
    die "--exclude '$pattern' matches everything; with deletion enabled that empties the backup for that path"
  fi
  # rsync still reads its old prefixes here: `- *` is `*`, and `!` clears the list.
  if [[ $pattern == [-+]\ * || $pattern == '!' ]]; then
    die "--exclude '$pattern' is a filter rule to rsync, not a pattern"
  fi
  EXCLUDES+=("$pattern")
}

# `--target --prune` with the target forgotten must not create a directory named
# --prune. A path that begins with a dash can be passed as --target=-x or as
# ./-x.
need_value() {
  local flag=$1 value=$2
  if [ -z "$value" ]; then
    die "$flag requires a value"
  fi
  case "$value" in
    -*) die "$flag was given '$value', which looks like another option. Use ${flag}=$value if it really is a path." ;;
  esac
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
      -p | --paths)
        need_value "$1" "${2-}"
        add_path base --paths "$2"
        shift 2
        ;;
      -p=* | --paths=*)
        add_path base --paths "${1#*=}"
        shift
        ;;
      -e | --extra-paths)
        need_value "$1" "${2-}"
        add_path extra --extra-paths "$2"
        shift 2
        ;;
      -e=* | --extra-paths=*)
        add_path extra --extra-paths "${1#*=}"
        shift
        ;;
      -t | --target)
        need_value "$1" "${2-}"
        target=$2
        shift 2
        ;;
      -t=* | --target=*)
        target=${1#*=}
        shift
        ;;
      -n | --dry-run)
        dry_run=1
        shift
        ;;
      -v | --verbose)
        verbose=1
        shift
        ;;
      # No short form: rsync's own -x is --one-file-system, which this script
      # never passes.
      --exclude)
        need_value "$1" "${2-}"
        add_exclude "$2"
        shift 2
        ;;
      --exclude=*)
        add_exclude "${1#*=}"
        shift
        ;;
      --exclude-caches)
        exclude_caches=1
        shift
        ;;
      --prune)
        prune=1
        shift
        ;;
      --allow-empty)
        allow_empty=1
        shift
        ;;
      --)
        shift
        break
        ;;
      -*)
        die "unknown option: $1  (try --help)"
        ;;
      *)
        die "unexpected argument: $1  (paths go through --paths)"
        ;;
    esac
  done
  [ $# -eq 0 ] || die "unexpected argument after --: $1"
}

# Checked against the resolved path rather than the string: "$HOME/../$USER" is
# $HOME however it is spelled.
check_target_sanity() {
  local resolved_target=$1 src resolved_src home uid
  [ "$resolved_target" != "/" ] || die "refusing to back up into /"
  # A home, or what holds one, where --prune would remove it. The users' too:
  # under sudo, HOME is root's.
  local -a homes=("${HOME:-}")
  while IFS=: read -r _ _ uid _ _ home _ || [ -n "$uid" ]; do
    [[ $uid =~ ^[1-9][0-9]{0,2}$ ]] || homes+=("$home") # not a system user's
  done < /etc/passwd
  for home in "${homes[@]}"; do
    [ -n "$home" ] || continue
    home=$(readlink -m -- "$home")
    case "$home/" in
      "$resolved_target"/*) die "refusing to back up into a home directory, or one that holds it: $home" ;;
    esac
  done

  for src in "${PATHS[@]}"; do
    resolved_src=$(readlink -m -- "$src")
    [ "$resolved_src" != "$resolved_target" ] ||
      die "target is also a source: $src"
    # A target INSIDE a source would be copied into itself, growing without
    # bound. A source inside the TARGET is the mirror image: the sync would
    # delete the source while reading it.
    case "$resolved_target/" in
      "$resolved_src"/*) die "target is inside the source $src" ;;
    esac
    case "$resolved_src/" in
      "$resolved_target"/*) die "source $src is inside the target" ;;
    esac
  done
}

# The pair name comes from the resolved path. `--paths .` would otherwise give
# <target>/., which is <target> itself, and --delete would remove every other
# pair in it; `..` has the same shape. The cost is that a symlinked source is
# named after its target.
#
# Callers must not write `local base=$(pair_name ...)`: the die below only
# leaves the command substitution's subshell, and `local` would mask the failed
# status that makes errexit stop the script.
pair_name() {
  local resolved
  resolved=$(readlink -m -- "$1")
  [ "$resolved" != "/" ] || die "refusing to back up the whole of / as a single pair: $1"
  basename -- "$resolved"
}

# Two sources with the same basename would share one target directory: the
# second would erase the first's contents and be reported as a success.
check_basename_collisions() {
  local -A seen=()
  local src base
  for src in "${PATHS[@]}"; do
    base=$(pair_name "$src")
    if [ -n "${seen[$base]:-}" ]; then
      if [ "${seen[$base]}" = "$src" ]; then
        die "the same source is given twice: $src"
      fi
      die "two sources map to <target>/$base: ${seen[$base]} and $src"
    fi
    seen[$base]=$src
  done
}

# -a on a filesystem without Unix metadata, normal for a USB stick, gives a wall
# of chown failures and a non-zero exit on a good backup.
rsync_metadata_flags() {
  local fstype probe=$1
  # Walk up to something that exists: --dry-run does not create the target, and
  # stat -f on a missing path returns nothing, so the dry run would predict -a
  # for a FAT stick where the real run uses -rt.
  while [ ! -e "$probe" ] && [ "$probe" != "/" ]; do
    probe=$(dirname -- "$probe")
  done
  fstype=$(stat -f -c %T -- "$probe" 2> /dev/null || printf 'unknown')
  # cifs/smb is deliberately absent below: mounted with the unix extensions it
  # carries Unix metadata, and when it cannot, rsync says so loudly.
  case "$fstype" in
    msdos | vfat | exfat | ntfs | ntfs3 | fuseblk)
      # No -l: these filesystems cannot store a symlink. Without it rsync prints
      # "skipping non-regular file" and exits 0. --modify-window=1 because FAT
      # "represents times with a 2-second resolution" (rsync(1)): at the default
      # window of 0 every run would copy everything again.
      warn "target filesystem is $fstype: no Unix ownership, permissions or"
      warn "symlinks. Syncing contents and timestamps only; symlinks skipped."
      printf '%s\n' "-rt --modify-window=1"
      ;;
    *)
      printf '%s\n' "-a"
      ;;
  esac
}

# The classic way an rsync backup destroys data: a source whose filesystem is
# not mounted is present, readable and empty, and rsync deletes its backup.
# Refused only when the source has no entries at all and the target has some;
# --allow-empty overrides.
#
# Globbing rather than find, so that a missing binary cannot disable this guard.
# A subshell, so that `shopt` does not leak to the caller.
dir_is_empty() (
  shopt -s nullglob dotglob
  set -- "$1"/*
  [ "$#" -eq 0 ]
)

# One run per target at a time: two rsyncs with --delete on one tree remove what
# the other is writing. flock is released however the process dies.
#
# The target directory itself is the lock: flock takes a read descriptor, even
# from a user who does not own it, and the kernel resolves two paths to one
# directory (a bind mount, a second mountpoint) to the same lock. A lock file
# inside the target would be extraneous on every run and deleted by --prune.
take_lock() {
  if ! command -v flock > /dev/null 2>&1; then
    warn "flock is not available; running unserialised"
    return 0
  fi
  # The target is absent only under --dry-run, which writes nothing to protect.
  #
  # The braces are needed: `exec` with no command applies its redirections to
  # the shell for good, so without the group 2>/dev/null would silence every
  # later warn and die.
  if ! { exec 9< "$1"; } 2> /dev/null; then
    warn "could not open the target to lock it; running unserialised"
    return 0
  fi
  if ! flock -n 9; then
    die "another rsync-backup is already running against this target"
  fi
}

# The Cache Directory Tagging Specification: a directory is a cache if it holds
# a file named CACHEDIR.TAG whose first 43 bytes are the signature below. Why
# neither directory names nor .gitignore are consulted is in docs/rsync-backup.md, under
# --exclude-caches.
readonly CACHEDIR_SIGNATURE='Signature: 8a477f597d28d172789f06886806bc55'

# Emits NUL-separated --exclude arguments, anchored with a leading slash so that
# they are relative to this pair's transfer root.
cache_excludes() {
  local root tag dir rel
  # Resolved first: a trailing slash in the source would cost the pattern its
  # leading slash, and rsync would then match it at any depth and skip every
  # same-named directory in the tree.
  root=$(readlink -m -- "$1")
  while IFS= read -r -d '' tag; do
    [ "$(head -c 43 -- "$tag" 2> /dev/null)" = "$CACHEDIR_SIGNATURE" ] || continue
    dir=${tag%/CACHEDIR.TAG}
    rel=${dir#"$root"}
    if [ -z "$rel" ]; then
      warn "$(basename -- "$root"): the source itself is tagged as a cache; skipping nothing"
      continue
    fi
    # The path is a pattern to rsync, and with --delete-excluded a `[1]` in it
    # would delete the backup of another directory. rsync(1): a backslash
    # escapes only in a pattern that has a wildcard, and is literal otherwise.
    case $rel in
      *[*?[]*)
        rel=${rel//\\/\\\\}
        rel=${rel//\*/\\*}
        rel=${rel//\?/\\?}
        rel=${rel//\[/\\[}
        ;;
    esac
    printf -- '--exclude=%s/\0' "$rel"
  done < <(find "$root" -type f -name CACHEDIR.TAG -print0 2> /dev/null)
}

main() {
  parse_args "$@"

  # After parse_args, so that --help works on a machine without rsync. Only
  # rsync is fatal: take_lock degrades with a warning when flock is missing,
  # and `find` is not needed here (see dir_is_empty).
  command -v rsync > /dev/null 2>&1 || die "required command not found: rsync"
  # Here rather than beside its use: whatever can reject the invocation must do
  # so before the target is created, as exit 2 promises.
  if [ "$exclude_caches" -eq 1 ] && ! command -v find > /dev/null 2>&1; then
    die "--exclude-caches needs find, which is not on PATH"
  fi

  [ -n "$target" ] || die "--target is required  (try --help)"

  # --paths replaces the defaults; --extra-paths adds to whatever remains.
  if [ "${#BASE_PATHS[@]}" -gt 0 ]; then
    PATHS=("${BASE_PATHS[@]}")
  else
    [ -n "${HOME:-}" ] ||
      die "the default paths are relative to \$HOME and HOME is not set; pass --paths"
    PATHS=("${DEFAULT_PATHS[@]}")
  fi
  [ "${#EXTRA_PATHS[@]}" -eq 0 ] || PATHS+=("${EXTRA_PATHS[@]}")

  check_basename_collisions

  # Resolve before creating, so the refusals below see the real destination
  # even when it does not exist yet. readlink -m does not require existence.
  local resolved_target
  refuse_newline "$target"
  resolved_target=$(readlink -m -- "$target")
  check_target_sanity "$resolved_target"

  if [ ! -d "$resolved_target" ]; then
    if [ "$dry_run" -eq 1 ]; then
      note "would create target directory: $resolved_target"
    else
      mkdir -p -- "$resolved_target" ||
        die "could not create target directory: $resolved_target"
      note "created target directory: $resolved_target"
    fi
  fi

  take_lock "$resolved_target"

  local metadata_flag
  metadata_flag=$(rsync_metadata_flags "$resolved_target")

  # --delete-delay computes the deletions during the transfer and applies them
  # after it completes, so an interrupted run deletes nothing.
  #
  # No -x/--one-file-system: a btrfs host can have subvolumes inside the
  # home directory, each with its own st_dev, and -x would silently skip them.
  #
  # metadata_flag may carry two words (-rt --modify-window=1).
  # shellcheck disable=SC2206  # word-splitting $metadata_flag is the point
  local -a rsync_flags=($metadata_flag -H --delete-delay)
  if [ "$dry_run" -eq 1 ]; then
    rsync_flags+=(--dry-run --itemize-changes)
  fi
  # --human-readable only formats the numbers that -v and --stats print.
  if [ "$verbose" -eq 1 ]; then
    rsync_flags+=(--verbose --human-readable)
  fi
  # A pattern acts on a pair's contents, not on the pair. A file source is the
  # exception: excluding it by name transfers nothing, and its old copy in the
  # target stays, since no directory is synchronised (docs/rsync-backup.md).
  local pattern
  for pattern in ${EXCLUDES[@]+"${EXCLUDES[@]}"}; do
    rsync_flags+=("--exclude=$pattern")
  done

  # An exclusion has to hold for the target too: by default rsync protects
  # excluded files from deletion, and a copy made by an earlier run would stay,
  # unseen, inside the pair. --info=DEL because rsync otherwise mentions
  # deletions only under -v.
  #
  # --ignore-errors is deliberately absent: without it rsync skips deletion when
  # the sender could not read part of the tree ("IO error encountered --
  # skipping file deletion").
  if [ "${#EXCLUDES[@]}" -gt 0 ] || [ "$exclude_caches" -eq 1 ]; then
    rsync_flags+=(--delete-excluded --info=DEL)
  fi

  # Expected names come from the configured list, not from what synced:
  # otherwise --prune would delete the backup of a source that is temporarily
  # absent, precisely when the original is unreachable.
  local src base dest rc from other
  local synced=0

  local -a expected=()
  for src in "${PATHS[@]}"; do expected+=("$(pair_name "$src")"); done

  for src in "${PATHS[@]}"; do
    if [ "$interrupted" -eq 1 ]; then
      break
    fi
    if [ ! -e "$src" ]; then
      warn "skipping, does not exist: $src"
      continue
    fi
    base=$(pair_name "$src")
    dest="$resolved_target/$base"
    # Resolved: rsync would copy a link to a file as a link, and take a relative
    # path with a colon for another machine.
    from=$(readlink -m -- "$src")

    # rsync follows it, and would delete where it leads, outside the target.
    if [ -L "$dest" ]; then
      warn "$base: the target entry is a symlink; refusing to write through it."
      worst=1
      continue
    fi

    # A target that ignores case has one entry for `music` and `Music`. Also when
    # the other is missing now: this would overwrite its backup.
    for other in "${expected[@]}"; do
      if [ "$other" != "$base" ] && [ ! -L "$resolved_target/$other" ] && [ "$dest" -ef "$resolved_target/$other" ]; then
        warn "$base: the target has one entry for this name and $other; refusing."
        warn "$base: it ignores case, or the two are hard links of one file."
        worst=1
        continue 2
      fi
    done

    if [ -d "$src" ] && [ "$allow_empty" -eq 0 ] &&
      dir_is_empty "$src" && [ -d "$dest" ] && ! dir_is_empty "$dest"; then
      warn "$base: source is EMPTY but its backup is not -- refusing."
      warn "$base: this is what an unmounted source looks like. If the"
      warn "$base: directory really was emptied, pass --allow-empty."
      worst=1
      continue
    fi

    # rsync would put the file inside the directory and exit 0. The reverse
    # (directory source, file destination) fails loudly inside rsync.
    if [ ! -d "$src" ] && [ -d "$dest" ]; then
      warn "$base: source is a file but the target entry is a directory;"
      warn "$base: refusing, since rsync would nest the file inside it."
      worst=1
      continue
    fi

    # Per pair: the exclusions are anchored to its transfer root.
    local -a pair_flags=()
    if [ "$exclude_caches" -eq 1 ] && [ -d "$src" ]; then
      mapfile -t -d '' pair_flags < <(cache_excludes "$src")
      if [ "${#pair_flags[@]}" -gt 0 ]; then
        note "      ${#pair_flags[@]} tagged cache director$([ "${#pair_flags[@]}" -eq 1 ] && printf 'y' || printf 'ies') excluded"
      fi
    fi

    rc=0
    if [ -d "$src" ]; then
      # Trailing slashes on both sides: contents of src become contents of dest.
      # Without the source slash rsync would create dest/base.
      note "sync  $src/  ->  $dest/"
      rsync "${rsync_flags[@]}" ${pair_flags[@]+"${pair_flags[@]}"} -- "$from/" "$dest/" || rc=$?
    else
      # --delete has nothing to act on for a single file.
      note "copy  $src  ->  $dest"
      rsync "${rsync_flags[@]}" -- "$from" "$dest" || rc=$?
    fi

    # Pairs transferred, not pairs reached: a run in which every pair was
    # refused must not prune. Exit 24 counts: files vanished mid-copy, the rest
    # transferred.
    case "$rc" in
      0 | 24) synced=$((synced + 1)) ;;
    esac

    case "$rc" in
      0) ;;
      20)
        # rsync(1) exit 20: "Received SIGUSR1 or SIGINT". Recorded here as well
        # as in the trap because `kill -INT` aimed at rsync alone reaches only
        # rsync.
        interrupted=1
        [ "$signal_number" -ne 0 ] || signal_number=2
        ;;
      24)
        # rsync(1) exit 24: "Partial transfer due to vanished source files".
        # Normal in a live home directory.
        warn "$base: some files vanished while copying (rsync 24)"
        ;;
      *)
        warn "$base: rsync failed with exit $rc"
        worst=1
        ;;
    esac
  done

  # An interrupted run has not judged the sources it did not reach, and a run
  # that synced nothing is what a wrong $HOME or an unmounted home looks like.
  # Neither can say what in the target is extraneous.
  if [ "$prune" -eq 1 ] && [ "$interrupted" -eq 1 ]; then
    warn "not pruning: the run was interrupted before it finished"
    prune=0
  fi
  if [ "$prune" -eq 1 ] && [ "$synced" -eq 0 ]; then
    warn "not pruning: no source was found, so the target cannot be judged"
    prune=0
  fi
  report_extraneous "$resolved_target" "${expected[@]+"${expected[@]}"}"

  if [ "$interrupted" -eq 1 ]; then
    note "interrupted -- $synced of ${#PATHS[@]} pairs completed"
    # 128+n is what a shell reports for a process killed by signal n.
    return $((128 + signal_number))
  fi
  if [ "$worst" -ne 0 ]; then
    note "finished WITH ERRORS"
  else
    note "finished"
  fi
  return "$worst"
}

# Entries in the target with no corresponding source. Reported always, removed
# only under --prune (see the note at the top of this file).
report_extraneous() {
  local dir=$1
  shift
  local -a sources=("${@}")
  local -a extra=()
  local entry base match src

  shopt -s nullglob dotglob
  for entry in "$dir"/*; do
    base=$(basename -- "$entry")
    match=0
    for src in ${sources[@]+"${sources[@]}"}; do
      # -ef: on a target that ignores case, `Music` is the backup of `music`.
      { [ "$src" = "$base" ] || [ "$dir/$src" -ef "$entry" ]; } && {
        match=1
        break
      }
    done
    [ "$match" -eq 0 ] && extra+=("$base")
  done
  shopt -u nullglob dotglob

  [ "${#extra[@]}" -gt 0 ] || return 0

  if [ "$prune" -eq 0 ]; then
    note ""
    note "in the target but matching no source (kept; --prune removes them):"
    printf '  %s\n' "${extra[@]}"
    return 0
  fi

  note ""
  for base in "${extra[@]}"; do
    # A signal has to stop this loop too. The rm in flight cannot be recalled,
    # but no further one is started.
    if [ "$interrupted" -eq 1 ]; then
      warn "interrupted -- leaving the remaining extraneous entries alone"
      break
    fi
    if [ "$dry_run" -eq 1 ]; then
      note "would prune  $dir/$base"
    else
      note "prune  $dir/$base"
      rm -rf -- "${dir:?}/$base" || {
        warn "could not remove $dir/$base"
        worst=1
      }
    fi
  done
}

main "$@"
