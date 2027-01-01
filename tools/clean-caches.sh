#!/usr/bin/env bash
#
# clean-caches — remove cache directories, found by their CACHEDIR.TAG. Why it decides as it does:
# docs/tools.md.

set -euo pipefail
unset TMOUT # it limits each read, and so how long find can take to the next tag

PROG=${0##*/}
# The first 43 bytes of a tag: https://bford.info/cachedir/
SIGNATURE="Signature: 8a477f597d28d172789f06886806bc55"

DRY_RUN=0
QUIET=0
NAMES=()
ROOTS=()
declare -A IS_ROOT
ONE_FS=0

FOUND=()           # each with a / at its end
declare -A NAMED   # those found by --name
declare -A HELD    # what is not to be removed, and why
declare -A MOUNTED # where something is
HOMES=()
TARGETS=()
REMOVED=0 KEPT=0 FAILED=0
UNREAD=0  # something could not be read
SIGNAL="" # that came during the removals

usage() {
  cat << EOF
$PROG — remove cache directories, found by their CACHEDIR.TAG

Usage: $PROG [options] DIR...

Searches each DIR, and removes every directory that is tagged as a cache, the DIR itself included, with
all that is in it. It does not ask: try it with --dry-run.

Options:
  -n, --dry-run          list what would be removed, and remove nothing
      --name NAME        remove the directories of this name too, tagged or not: node_modules, .venv.
                         The whole name, and no pattern. Can be repeated
  -x, --one-file-system  leave out what is mounted in a DIR
  -q, --quiet            print only the summary, and errors
  -h, --help             show this help

  The NAME can follow its option after an '=' too.

A tag says that a directory can be left out of backups, which for some is not that it can be lost:
  - Environments (virtualenv, uv, pixi) and what direnv, kas, Meltano and pipx tag are kept: they can hold
    what was installed or changed by hand, or a database. --name removes them, and so does a cache around
    them.
  - One that somebody tagged by hand is removed as any other.

It never removes a directory that something is mounted in, nor one that holds your home directory, and
does not search those of the system, such as /usr and /etc. Do not run it as root where others can write:
they could tag any directory.

Ctrl-C stops it. What a cache still holds then keeps its tag, so the next run finds it.

Exit status: 0 for success, also if there was nothing to remove; 1 if something could not be read or
removed; 2 for a mistake in the options, or a DIR that is refused: then nothing was removed; 130 after
Ctrl-C, 143 after a SIGTERM.
EOF
}

err() { printf '%s: %s\n' "$PROG" "$*" >&2; }
die() {
  err "$*"
  echo "Try '$PROG --help' for usage." >&2
  exit 2
} # usage error
fail() {
  err "$*"
  exit 1
}
say() { ((QUIET)) || printf '%s  %q%s\n' "$@"; } # say WHAT PATH WHY

# ---------- options ----------

parse_args() {
  while (($# > 0)); do
    case $1 in
      --name)
        [[ ${2-} != -* ]] || die "option '$1' was given '$2', which looks like another option: for a directory of that name, $1=$2"
        add_name "${2-}"
        shift
        ;;
      --name=*) add_name "${1#*=}" ;;
      -n | --dry-run) DRY_RUN=1 ;;
      -x | --one-file-system) ONE_FS=1 ;;
      -q | --quiet) QUIET=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      --)
        shift
        break
        ;;
      -*) die "unknown option: $1" ;;
      *) add_root "$1" ;;
    esac
    shift
  done
  while (($# > 0)); do
    add_root "$1"
    shift
  done
  ((${#ROOTS[@]})) || die "no directory given"
}

add_name() {
  [[ -n $1 ]] || die "option '--name' requires a value"
  # find takes a pattern: \ is part of one too
  [[ $1 != *[/*?[\\]* && $1 != @(.|..) ]] || die "--name takes the name of a directory, not a path or a pattern: '$1'"
  NAMES+=("$1")
}

add_root() {
  local dir
  resolve dir "$1" && [[ -d $dir ]] || die "no such directory: '$1'"
  case $dir/ in
    /usr/local/* | /usr/src/*) ;;
    // | /run/ | /var/ | /bin/* | /boot/* | /dev/* | /efi/* | /etc/* | /gnu/* | /lib/* | /lib32/* | /lib64/* | \
      /libx32/* | /nix/* | /ostree/* | /proc/* | /sbin/* | /sys/* | /sysroot/* | /usr/*) die "refusing to search $dir: it is the system's" ;;
  esac
  ROOTS+=("$dir")
  IS_ROOT[$dir]=1
}

# resolve VARIABLE PATH: sets it to the path without links, whatever its name ends in; fails if there is none.
resolve() { IFS= read -rd '' "$1" < <(readlink -ez -- "$2"); }

# ---------- what to remove ----------

# Each list below ends with a mark that says how the command that made it ended. `wait "$!"` is to say that
# too, but Bash 5.3 at times knows no such process, if that one was fast.

# Sets HOMES: the caller's, and that of who ran sudo, which sets no $SUDO_HOME before 1.9.17.
find_homes() {
  local home sudo_home=""
  [[ -z ${SUDO_USER-} ]] || IFS=: read -r _ _ _ _ _ sudo_home _ < <(getent passwd "$SUDO_USER") || true
  for home in "${HOME-}" "$sudo_home"; do
    [[ -n $home ]] || continue
    # -m, as the way to it can be one that the caller may not go
    IFS= read -rd '' home < <(readlink -mz -- "$home")
    hold "$home" "it holds a home directory"
    [[ ! -d $home ]] || HOMES+=("$home")
  done
}

# find_caches: prints each tag (t), directory of a NAME (n, and its depth) and home directory (h). That one is
# known by its inode too: rm could reach it by another path, as through a bind mount.
find_caches() {
  local home name options=(-ignore_readdir_race) tests=() status=0
  ((ONE_FS == 0)) || options+=(-xdev)
  for home in "${HOMES[@]}"; do tests+=(-type d -samefile "$home" -printf 'h%p\0' ','); done
  for name in "${NAMES[@]}"; do tests+=(-type d -name "$name" -printf 'n%d%p\0' ','); done
  find "${ROOTS[@]}" "${options[@]}" "${tests[@]}" -type f -name CACHEDIR.TAG -printf 't%p\0' || status=$?
  printf 'end%d\0' "$status"
}

# hold PATH WHY: it is not to be removed, nor is any directory that it is in.
hold() {
  local path=$1
  while [[ -n $path ]]; do
    HELD[$path]=$2
    path=${path%/*}
  done
}

search() {
  local found="" path
  while IFS= read -rd '' found && [[ $found != end* ]]; do
    path=/${found#*/}
    case $found in
      h*) hold "$path" "it holds a home directory" ;;
      n0*) ;; # a DIR is not removed for its own name
      n*)
        NAMED[$path]=1
        FOUND+=("$path/")
        ;;
      *) FOUND+=("${path%CACHEDIR.TAG}") ;;
    esac
  done < <(find_caches)
  case $found in
    end0) ;;
    end1) UNREAD=1 ;;                   # find has said what
    *) fail "the search did not end" ;; # so what it did not print can be a home directory
  esac
}

# After the search, which can itself mount something.
hold_mounts() {
  local mount=""
  while IFS= read -r mount && [[ $mount != ok ]]; do
    printf -v mount %b "$mount" # blanks are \x20
    MOUNTED[$mount]=1
    hold "$mount" "something is mounted in it"
  done < <(findmnt -rno TARGET && echo ok)
  [[ $mount == ok ]] || fail "cannot list what is mounted"
}

# choose: sets TARGETS. In byte order, and with a / at their end, what is in a directory comes right after it:
# so the last one chosen is the only one that can hold the next.
choose() {
  local dir last="" sorted
  mapfile -d '' -t sorted < <(printf '%s\0' "${FOUND[@]}" | LC_ALL=C sort -zu && printf 'ok\0')
  [[ ${sorted[*]: -1} == ok ]] || fail "cannot sort what was found"
  unset 'sorted[-1]'
  for dir in "${sorted[@]}"; do
    [[ -z $last || $dir != "$last"* ]] || continue
    ! elsewhere "${dir%/}" || continue
    wanted "${dir%/}" || continue
    last=$dir
    TARGETS+=("${dir%/}")
  done
}

# elsewhere PATH: -x leaves it out, as it is on what is mounted below its DIR. find -xdev does not see a
# bind mount of the same file system.
elsewhere() {
  local path=$1
  ((ONE_FS)) || return
  until [[ -n ${IS_ROOT[$path]-} ]]; do
    [[ -z ${MOUNTED[$path]-} ]] || return 0
    path=${path%/*}
  done
  return 1
}

# wanted PATH: it is a cache, or was named, and can go.
wanted() {
  [[ -n ${NAMED[$1]-} ]] || is_cache "$1" || return
  [[ -n ${HELD[$1]-} ]] || return 0
  err "not removed: $(printf %q "$1"): ${HELD[$1]}"
  FAILED=$((FAILED + 1))
  return 1
}

# gone DIR: its program removed it meanwhile. One whose path is longer than PATH_MAX only looks so.
gone() {
  local LC_ALL=C # for bytes
  [[ ! -d $1 ]] && ((${#1} < 4096))
}

is_cache() {
  local text why=""
  # -n, as -N leaves NULs out, and would take a wrong signature
  # -v: an error leaves $text unset, and the end of the file does not
  # No `if !`: Bash does not invert a redirection that fails
  { IFS= read -r -d '' -n 1000 text || [[ -v text ]]; } 2> /dev/null < "$1/CACHEDIR.TAG" || {
    ! gone "$1" || return
    err "cannot read $(printf %q "$1/CACHEDIR.TAG")"
    UNREAD=1
    return 1
  }
  [[ $text == "$SIGNATURE"* ]] || return
  if [[ -e $1/pyvenv.cfg ]]; then
    why="a Python environment"
  elif [[ -d $1/conda-meta ]]; then
    why="a conda environment"
  elif [[ $text =~ "created by "(direnv|kas|Meltano|pipx) ]]; then
    why="tagged by ${BASH_REMATCH[1]}, for which it is more than a cache"
  fi
  [[ -n $why ]] || return 0
  say kept "$1" ": $why"
  KEPT=$((KEPT + 1))
  return 1
}

# ---------- the removals ----------

# remove DIR: its tag last, so that what is left of one that could not be removed is found again.
remove() {
  local tag=""
  [[ ! -f $1/CACHEDIR.TAG ]] || IFS= read -rd '' tag 2> /dev/null < "$1/CACHEDIR.TAG" || true
  # The long options are for what was mounted in it since the search, if it is another file system
  find "$1" -mindepth 1 -maxdepth 1 ! \( -type f -name CACHEDIR.TAG \) \
    -exec rm -rf --one-file-system --preserve-root=all -- {} + || return
  rm -f -- "$1/CACHEDIR.TAG" && rmdir -- "$1" && return
  # Something writes in it, as a build does, or the directory that it is in is read-only
  [[ -z $tag || ! -d $1 || -e $1/CACHEDIR.TAG ]] || printf %s "$tag" > "$1/CACHEDIR.TAG"
  return 1
}

remove_all() {
  local dir signal
  # Ctrl-C reaches rm too. Any other signal waits for the one that is being removed: Bash would end at
  # once, and leave rm running.
  for signal in HUP INT TERM; do
    # shellcheck disable=SC2064  # $signal is this one's now
    ((DRY_RUN)) || trap "SIGNAL=$signal" "$signal"
  done
  for dir in "${TARGETS[@]}"; do
    [[ -z $SIGNAL ]] || break
    [[ -d $dir ]] || continue # it went meanwhile
    if ((DRY_RUN)); then
      say "would remove" "$dir" ""
    elif remove "$dir"; then
      say removed "$dir" ""
    else
      [[ -n $SIGNAL ]] || err "could not remove $(printf %q "$dir")"
      FAILED=$((FAILED + 1))
      continue
    fi
    REMOVED=$((REMOVED + 1))
  done
  [[ -z $SIGNAL ]] || interrupted
}

# The signal again, so that the caller sees what ended the script: a loop in a shell goes on after a
# Ctrl-C if its command only exits.
interrupted() {
  err "interrupted: $REMOVED of ${#TARGETS[@]} removed"
  trap - "$SIGNAL"
  kill -s "$SIGNAL" "$$"
  exit $((128 + $(kill -l "$SIGNAL"))) # the first process of a container does not die of it
}

main() {
  local removed=removed
  parse_args "$@"
  find_homes
  cd / # find fails if it cannot return to where it was started, as in the directory of another user
  search
  if ((${#FOUND[@]})); then
    hold_mounts
    choose
    remove_all
  fi
  ((DRY_RUN == 0)) || removed="would be removed"
  if ((REMOVED + KEPT + FAILED + UNREAD == 0)); then
    echo "no cache directories found"
  else
    echo "$REMOVED $removed, $KEPT kept, $FAILED failed"
  fi
  ((FAILED + UNREAD == 0))
}

main "$@"
