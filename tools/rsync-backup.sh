#!/usr/bin/env bash
#
# rsync-backup — mirror directories and files into a backup directory, with rsync. What it refuses, and
# why: docs/rsync-backup.md.

set -euo pipefail
shopt -s nullglob dotglob
# TMOUT limits each read, and RSYNC_* are options to rsync
unset TMOUT "${!RSYNC_@}"

PROG=${0##*/}
# The first 43 bytes of a CACHEDIR.TAG: https://bford.info/cachedir/
SIGNATURE="Signature: 8a477f597d28d172789f06886806bc55"
DEFAULT_PATHS=(Documents code Music Videos .dotfiles Audios) # in the home directory

TARGET=""
PATHS=()
DEFAULTS=0
DRY_RUN=0
VERBOSE=0
PRUNE=0
ALLOW_EMPTY=0
EXCLUDE_CACHES=0
EXCLUDES=()

NAMES=() # in the target
# by name: as it was given, without links, and that it is a default, which may be missing
declare -A GIVEN=() SOURCES=() OPTIONAL=()
HOMES=()
# What is mounted, by ID. FILE_SYSTEMS has their major:minor, and FS_ROOTS the path in them that is mounted
PARENTS=() MOUNTS=() FILE_SYSTEMS=() FS_ROOTS=() TYPES=() DEVICES=()
declare -A ON=()      # by the ID of a mount and a path in it: what is mounted there
declare -A MOUNTED=() # by where: what was mounted there at the start
ABSENT=()             # where fstab mounts something that was not mounted then
PATTERNS=()           # of what rsync leaves out, besides EXCLUDES
PID=""                # of what runs now
SIGNAL=""             # that came meanwhile
DONE=0 SKIPPED=0 FAILED=0

usage() {
  cat << EOF
$PROG — mirror directories and files into a backup directory

Usage: $PROG -t DIR [options] [PATH...]

Makes DIR/NAME the same as each PATH, where NAME is the last part of the PATH. What is no longer in the
PATH is deleted from DIR/NAME, once all the rest was copied. Without a PATH, those of this list that
exist, in the home directory: ${DEFAULT_PATHS[*]}.

Options:
  -t, --target DIR       where the backup goes (required). It has to exist
  -d, --defaults         the paths of the list too, with those given
  -n, --dry-run          show what would be copied and deleted, and change nothing
  -v, --verbose          list every file that is copied
      --exclude PATTERN  leave out what matches, in each directory. A pattern of rsync: without a slash it
                         matches at any depth, with one at its start only at the top of the PATH. Can be
                         repeated
      --exclude-caches   leave out directories that are tagged as a cache by a CACHEDIR.TAG
      --allow-empty      back up a PATH that is empty, or that lacks a disk of /etc/fstab, though its
                         backup is not: that is refused, as what an unmounted disk looks like
      --prune            delete from DIR all that is not the backup of a PATH. Only if none failed
  -h, --help             show this help

  A value can follow its option after an '=' too.

What is left out is deleted from the backup too: try a new --exclude, or --prune, with --dry-run.

Give a directory on the disk of the backup, and not where it is mounted: /media/stick/backup does not
exist while the stick is not there, and nothing is written to the wrong disk.

ACLs and extended attributes are not copied, and owners only by root. On FAT and exFAT, neither are links,
owners and permissions.

Exit status: 0 if all was backed up; 1 if a PATH is missing or failed, or its backup would be lost, if
something could not be pruned, if there was nothing to back up, or if the DIR is missing, not mounted, not
readable, or in use by another $PROG; 2 for a mistake in the options, or a DIR or PATH that is never
accepted: then nothing was changed; 130 after Ctrl-C, 143 after a SIGTERM.
EOF
}

err() { printf '%s: %s\n' "$PROG" "$*" >&2; }
warn() { err "warning: $*"; }
die() {
  err "$*"
  echo "Try '$PROG --help' for usage." >&2
  exit 2
} # usage error
fail() {
  err "$*"
  exit 1
}

# ---------- options ----------

# `-t -n` is a forgotten value, not a directory named "-n"
need_value() { # need_value OPTION VALUE-OR-EMPTY
  [[ -n $2 ]] || die "option '$1' requires a value"
  [[ $2 != -* ]] || die "option '$1' was given '$2', which looks like another option (a value like that goes after the long option and '=')"
}

parse_args() {
  while (($# > 0)); do
    case $1 in
      -t | --target | --exclude)
        need_value "$1" "${2-}"
        set_option "$1" "$2"
        shift
        ;;
      -t=* | --target=* | --exclude=*)
        [[ -n ${1#*=} ]] || die "option '${1%%=*}' requires a value"
        set_option "${1%%=*}" "${1#*=}"
        ;;
      -d | --defaults) DEFAULTS=1 ;;
      -n | --dry-run) DRY_RUN=1 ;;
      -v | --verbose) VERBOSE=1 ;;
      --exclude-caches) EXCLUDE_CACHES=1 ;;
      --allow-empty) ALLOW_EMPTY=1 ;;
      --prune) PRUNE=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      --)
        shift
        PATHS+=("$@")
        break
        ;;
      -*) die "unknown option: $1" ;;
      *) PATHS+=("$1") ;;
    esac
    shift
  done
  [[ -n $TARGET ]] || die "no --target given"
}

set_option() {
  case $1 in
    -t | --target) TARGET=$2 ;;
    --exclude) add_exclude "$2" ;;
  esac
}

# What is excluded is deleted too: a pattern for everything would empty the backup.
add_exclude() {
  [[ ! $1 =~ ^(\.?/)*\.?$ && ! $1 =~ ^(\.?/|\*\*+/)*[*?]*\*[*?]*$ ]] || die "--exclude '$1' matches everything, which would empty the backup"
  # rsync still reads its old prefixes here: `- *` is `*`, and `!` clears the list
  [[ $1 != [-+]\ * && $1 != '!' ]] || die "--exclude '$1' is a rule to rsync, and not a pattern"
  EXCLUDES+=("$1")
}

# ---------- paths ----------

# resolve VARIABLE PATH: sets it to the path without links, whatever its name ends in, as far as it exists
resolve() { IFS= read -rd '' "$1" < <(readlink -mz -- "$2"); }

# base_name VARIABLE PATH: sets it to the last part. In C, for to cut a name where a \ is next to half a UTF-8
# character, Bash 5.3 can else return other memory
base_name() {
  local LC_ALL=C path=$2
  while [[ $path == */ ]]; do path=${path%/}; done
  printf -v "$1" %s "${path##*/}"
}

# within PATH DIR: it is the DIR, or in it
within() { [[ $1/ == "${2%/}"/* ]]; }

add_path() { # add_path PATH [default]
  local path=$1 source name
  [[ -n $path ]] || die "a PATH is empty"
  resolve source "$path"
  [[ $source != / ]] || die "refusing to back up the whole of /: '$path'"
  # As it was given: a link that is gone then still has its backup's name
  base_name name "$path"
  [[ $name != @(.|..) ]] || name=${source##*/}
  if [[ -n ${SOURCES[$name]-} ]]; then
    [[ ${SOURCES[$name]} == "$source" ]] || die "two paths have the name $(printf %q "$name"): '${GIVEN[$name]}' and '$1'"
    return 0
  fi
  NAMES+=("$name")
  GIVEN[$name]=$1
  SOURCES[$name]=$source
  [[ -z ${2-} ]] || OPTIONAL[$name]=1
}

find_paths() {
  local path
  for path in "${PATHS[@]}"; do add_path "$path"; done
  ((DEFAULTS || ${#PATHS[@]} == 0)) || return 0
  [[ -n ${HOME-} ]] || die "the default paths are in the home directory, and HOME is not set"
  for path in "${DEFAULT_PATHS[@]}"; do add_path "$HOME/$path" default; done
}

find_target() {
  local given=$TARGET
  resolve TARGET "$given"
  case $TARGET/ in
    // | /run/ | /var/ | /var/lib/ | /bin/* | /boot/* | /dev/* | /efi/* | /etc/* | /gnu/* | /lib/* | /lib32/* | /lib64/* | \
      /libx32/* | /nix/* | /ostree/* | /proc/* | /sbin/* | /sys/* | /sysroot/* | /usr/*) die "refusing to back up into $TARGET: it is the system's" ;;
  esac
  [[ -e $TARGET ]] || fail "no such directory: '$given'. Is its disk mounted? If it is, create it"
  [[ -d $TARGET ]] || die "not a directory: '$given'"
  # Before it is known what is mounted, as this can mount it
  { exec 9< "$TARGET"; } 2> /dev/null || fail "cannot read the target: $(printf %q "$TARGET")"
}

# ---------- what is mounted, and where ----------

read_mounts() {
  local lines line fields id parent i
  PARENTS=() MOUNTS=() FILE_SYSTEMS=() FS_ROOTS=() TYPES=() DEVICES=() ON=()
  # Read at once, as it can change
  mapfile -t lines < /proc/self/mountinfo
  for line in "${lines[@]}"; do
    read -ra fields <<< "$line"
    for ((i = 6; i < ${#fields[@]}; i++)); do [[ ${fields[i]} != - ]] || break; done
    id=${fields[0]}
    # See proc_pid_mountinfo(5). A blank in a name is \040, and %b takes three digits after a \0
    PARENTS[id]=${fields[1]} FILE_SYSTEMS[id]=${fields[2]} TYPES[id]=${fields[i + 1]}
    printf -v "FS_ROOTS[$id]" %b "${fields[3]//\\0/\\00}"
    printf -v "MOUNTS[$id]" %b "${fields[4]//\\0/\\00}"
    printf -v "DEVICES[$id]" %b "${fields[i + 2]//\\0/\\00}"
  done
  ((${#MOUNTS[@]})) || fail "cannot list what is mounted"
  for id in "${!MOUNTS[@]}"; do
    parent=${PARENTS[id]}
    # The first one's is not listed
    [[ -n ${MOUNTS[parent]-} && $parent != "$id" ]] || parent=""
    ON["$parent ${MOUNTS[id]}"]=$id
  done
}

find_absent() {
  local mount
  # It fails too if fstab is empty, or there is none
  while IFS= read -r mount; do
    printf -v mount %b "$mount"
    [[ $mount == /* ]] || continue # swap has none
    resolve mount "$mount"
    [[ $mount == / ]] || is_mounted "$mount" || ABSENT+=("$mount") # in a chroot, / can be no mount
  done < <(findmnt --fstab -rno TARGET)
}

# locate PATH: sets AT to the ID of the mount that it is on, and PLACE to its file system and the path there.
# Two paths to one directory have the same PLACE.
locate() {
  local rest=${1#/} dir="" id LC_ALL=C # see base_name
  AT="" PLACE=$1
  # As the kernel does, one name after the other: what is mounted on a directory covers what is in it
  while true; do
    while id=${ON["$AT ${dir:-/}"]-} && [[ -n $id ]]; do AT=$id; done
    [[ -n $rest ]] || break
    dir+=/${rest%%/*}
    [[ $rest == */* ]] && rest=${rest#*/} || rest=""
  done
  # In a chroot, / can be no mount
  [[ -z $AT ]] || PLACE=${FILE_SYSTEMS[AT]}${FS_ROOTS[AT]%/}${1#"${MOUNTS[AT]%/}"}
}

is_mounted() { # is_mounted PATH: something is mounted there
  local mount
  for mount in "${MOUNTS[@]}"; do
    if [[ $mount == "$1" ]]; then return 0; fi
  done
  return 1
}

# look_in DIR: sets ROOTS to the places of the DIR, and of what is mounted in it
look_in() {
  local mount
  locate "$1"
  ROOTS=("$PLACE")
  for mount in "${MOUNTS[@]}"; do
    if within "$mount" "$1"; then locate "$mount" && ROOTS+=("$PLACE"); fi
  done
}

# found PATH: it is in one of the ROOTS
found() {
  local root
  locate "$1"
  for root in "${ROOTS[@]}"; do
    if within "$PLACE" "$root"; then return 0; fi
  done
  return 1
}

# mounted_in DIR: something is mounted below it
mounted_in() {
  local mount
  for mount in "${MOUNTS[@]}"; do
    if [[ $mount != "$1" ]] && within "$mount" "$1"; then return 0; fi
  done
  return 1
}

# Sets HOMES: the caller's, that of who ran sudo, which a directory service may not list, and all those
# that are no system user's.
find_homes() {
  local uid="" home homes=()
  [[ -z ${HOME-} ]] || homes+=("$HOME")
  # It ends with an "ok" if that did not fail. Its status could be had with `wait "$!"`, but Bash 5.3 at
  # times knows no such process, if that one was fast
  while IFS=: read -r _ _ uid _ _ home _ && [[ $uid != ok ]]; do
    [[ -z $home || $uid =~ ^[1-9][0-9]{0,2}$ ]] || homes+=("$home")
  done < <({ [[ -z ${SUDO_USER-} ]] || getent passwd "$SUDO_USER" || true; } && getent passwd && echo ::ok)
  [[ $uid == ok ]] || fail "cannot list the home directories"
  ((${#homes[@]})) || return 0
  mapfile -d '' HOMES < <(printf '%s\0' "${homes[@]}" | xargs -0 readlink -mz --)
  ((${#HOMES[@]} == ${#homes[@]})) || fail "cannot resolve the home directories"
}

# What would delete what is not a backup, or copy a directory into itself.
check_places() {
  local home name other ROOTS
  look_in "$TARGET"
  for home in "${HOMES[@]}"; do
    ! found "$home" || die "refusing to back up into a home directory, or what holds one: $(printf %q "$home")"
  done
  for name in "${NAMES[@]}"; do
    ! found "${SOURCES[$name]}" || die "'${GIVEN[$name]}' is in the target"
  done
  # A DIR/NAME can be a mount
  for name in "${NAMES[@]}"; do
    look_in "${SOURCES[$name]}"
    ! found "$TARGET" || die "the target is in '${GIVEN[$name]}'"
    for other in "${NAMES[@]}"; do
      ! found "$TARGET/$other" || die "$(printf %q "$TARGET/$other") is in '${GIVEN[$name]}'"
    done
    look_in "$TARGET/$name"
    for other in "${NAMES[@]}"; do
      [[ $other == "$name" ]] || ! found "$TARGET/$other" || die "$(printf %q "$TARGET/$other") is in $(printf %q "$TARGET/$name")"
    done
  done
}

# ---------- what runs ----------

# One run for a target at a time: what one copies, another could delete. Its directory is the lock, as a
# file in it would be in the way of --prune. What runs inherits it, and so holds it if this is killed.
lock() {
  local status=0
  flock -n 9 || status=$?
  case $status in
    0) ;;
    1) fail "another $PROG is writing to this target" ;;
    *) warn "this target cannot be locked: let no other $PROG write to it meanwhile" ;;
  esac
}

patterns() { ((${#PATTERNS[@]} == 0)) || printf '%s\0' "${PATTERNS[@]}"; }

# run COMMAND...: PATTERNS is its input. A signal is passed on, and ends this once the command has ended: on
# its own, Bash would end at once, or not before the command is done.
run() {
  local signal status
  PID=""
  for signal in HUP INT TERM; do
    # shellcheck disable=SC2064  # $signal is this one's now
    trap "SIGNAL=$signal; stop" "$signal"
  done
  "$@" < <(patterns) &
  PID=$!
  [[ -z $SIGNAL ]] || stop # it came before the PID was known
  while true; do
    status=0
    wait "$PID" || status=$?
    kill -0 "$PID" 2> /dev/null || break # else a signal ended the wait
  done
  trap - HUP INT TERM
  [[ -z $SIGNAL ]] || interrupted
  return "$status"
}

stop() { [[ -z $PID ]] || kill "$PID" 2> /dev/null || true; }

# The signal again, so that the caller sees what ended the script
interrupted() {
  err "interrupted: $DONE of ${#NAMES[@]} backed up"
  kill -s "$SIGNAL" "$$"
  exit $((128 + $(kill -l "$SIGNAL"))) # the first process of a container does not die of it
}

# ---------- the backup ----------

# refuse NAME WHY
refuse() {
  err "'${GIVEN[$1]}': $2"
  FAILED=$((FAILED + 1))
}

# is_empty DIR: one that cannot be read is not known to be
is_empty() {
  local entries=("$1"/*)
  [[ -r $1 ]] && ((${#entries[@]} == 0))
}

# note_mounts: sets MOUNTED. What autofs mounts can go and come again, and is left out
note_mounts() {
  local mount AT PLACE
  for mount in "${MOUNTS[@]}"; do
    locate "$mount"
    [[ ${TYPES[AT]-} == autofs ]] || MOUNTED[$mount]=$PLACE
  done
}

# same_target: ends the script if its path no longer leads to the directory that was opened at the start
same_target() { [[ $TARGET -ef /proc/self/fd/9 ]] || fail "the target was unmounted or moved meanwhile: $(printf %q "$TARGET")"; }

# still_mounted NAME [OUTCOME]: refuses it if what was mounted in the PATH, or holds it, is not what is there now; or if
# something is mounted in its backup, as rsync would delete what is on it
still_mounted() {
  local mount source=${SOURCES[$1]} dest=$TARGET/$1 AT PLACE
  same_target
  read_mounts
  for mount in "${!MOUNTED[@]}"; do
    if within "$mount" "$source" || within "$source" "$mount"; then
      locate "$mount"
      [[ $PLACE == "${MOUNTED[$mount]}" || ${TYPES[AT]-} == autofs ]] ||
        {
          refuse "$1" "$(printf %q "$mount") was unmounted meanwhile, and ${2-nothing is deleted}"; return 1
        }
    fi
  done
  ! mounted_in "$dest" || {
    refuse "$1" "something is mounted in $(printf %q "$dest"), and ${2-nothing is deleted}"; return 1
  }
}

# can_mirror NAME: refuses what would delete a backup, or something else
can_mirror() {
  local name=$1 source=${SOURCES[$1]} dest=$TARGET/$1 other mount
  still_mounted "$name" || return
  if [[ ! -e $source ]]; then
    if [[ -n ${OPTIONAL[$name]-} ]]; then
      warn "no such file or directory, skipped: '${GIVEN[$name]}'"
      SKIPPED=$((SKIPPED + 1))
    else
      refuse "$name" "no such file or directory"
    fi
    return 1
  fi
  # rsync follows it, and would delete where it leads
  [[ ! -L $dest ]] || {
    refuse "$name" "$(printf %q "$dest") is a link"; return 1
  }
  # `music` and `Music`, if the target ignores case. Also if one is missing now
  for other in "${NAMES[@]}"; do
    [[ $other == "$name" || -L $TARGET/$other || ! $dest -ef $TARGET/$other ]] ||
      {
        refuse "$name" "in the target, $(printf '%q is %q' "$name" "$other"): it ignores case, or has the two as hard links"; return 1
      }
  done
  if [[ -d $source ]]; then
    [[ ! -e $dest || -d $dest ]] || {
      refuse "$name" "$(printf %q "$dest") is not a directory"; return 1
    }
  else
    [[ ! -d $dest ]] || {
      refuse "$name" "$(printf %q "$dest") is a directory"; return 1
    }
  fi
  for mount in "${ABSENT[@]}"; do
    ! within "$dest" "$mount" || {
      refuse "$name" "$(printf %q "$mount") is not mounted"; return 1
    }
    ((ALLOW_EMPTY)) || ! loses "$source" "$dest" "$mount" ||
      {
        refuse "$name" "$(printf %q "$mount") is not mounted, but is in the backup. If it is to be deleted there: --allow-empty"; return 1
      }
  done
  if ((ALLOW_EMPTY == 0)) && [[ -d $source && -d $dest ]] && is_empty "$source" && ! is_empty "$dest"; then
    refuse "$name" "it is empty, and its backup is not. Is its disk mounted? If it is to be empty: --allow-empty"
    return 1
  fi
}

# loses SOURCE DEST MOUNT: what is missing at the MOUNT would be deleted from the DEST
loses() {
  local dir=$2
  if ! within "$1" "$3"; then
    within "$3" "$1" || return
    dir=$2${3#"$1"}
  fi
  [[ -d $dir ]] && ! is_empty "$dir"
}

# add_pattern PATH: one in the directory that is copied, which starts with a /
add_pattern() {
  local LC_ALL=C # see base_name
  # To rsync, \ is one only if there is a wildcard
  if [[ $1 == *[*?[]* ]]; then PATTERNS+=("${1//[\\*?[]/\\&}"); else PATTERNS+=("$1"); fi
}

# find_caches DIR: adds those in it to PATTERNS
find_caches() {
  local tag text cache LC_ALL=C # see base_name
  # What cannot be read, rsync says
  while IFS= read -rd '' tag; do
    text=""
    { IFS= read -rd '' -n 43 text < "$tag"; } 2> /dev/null || true
    [[ $text == "$SIGNATURE" ]] || continue
    cache=${tag%CACHEDIR.TAG}
    cache=${cache#"$1"}
    if [[ $cache == / ]]; then
      warn "it is tagged as a cache itself, and backed up: '$1'"
      continue
    fi
    add_pattern "$cache"
  done < <(find "$1" -type f -name CACHEDIR.TAG -print0 2> /dev/null)
}

# find_replaced SOURCE DEST: adds to PATTERNS the directories of the DEST that are something else in the SOURCE
find_replaced() {
  local dir
  [[ -d $2 ]] || return 0
  while IFS= read -rd '' dir; do
    [[ ! -L $1/$dir && (-d $1/$dir || ! -e $1/$dir) ]] || add_pattern "/$dir"
  done < <(find "$2" -mindepth 1 -type d -printf '%P\0' 2> /dev/null)
}

# has_nanoseconds DEST: the files in it do. NTFS has 100 of them as its unit, and others have whole seconds:
# there, no time would be the same as in the source
has_nanoseconds() {
  local time
  # Ten digits after the dot, of which the last one is a 0
  while read -r time; do
    if [[ $time != *000 ]]; then return 0; fi
  done < <(find "$1" -type f -printf '%T@\n' 2> /dev/null)
  return 1
}

# options_for DEST: sets OPTIONS, by what its file system can hold
options_for() {
  local type="" AT PLACE
  locate "$1"
  [[ -z $AT ]] || type=${TYPES[AT]}
  # which NTFS is too
  [[ $type != fuseblk ]] || type=$(lsblk -dno FSTYPE -- "${DEVICES[AT]}" 2> /dev/null) || type=""
  case $type in
    # Its times are of two seconds
    vfat | msdos | exfat) OPTIONS=(-rt --modify-window=1) ;;
    *) OPTIONS=(-aHS) ;;
  esac
  # By default rsync compares whole seconds, and a change in the same one is missed
  ! has_nanoseconds "$1" || OPTIONS+=(--modify-window=-1)
  OPTIONS+=(--info=del)
}

# unescape VARIABLE: it has a name as rsync prints it, with \#012 for a newline, in a locale without UTF-8 so for
# other bytes too, and a / after that of a directory
unescape() {
  local LC_ALL=C # see base_name
  local -n escaped=$1
  local rest=$escaped name="" head byte
  while [[ $rest == *'\#'[0-7][0-7][0-7]* ]]; do
    head=${rest%%'\#'[0-7][0-7][0-7]*}
    rest=${rest#"$head"'\#'}
    printf -v byte %b "\\0${rest:0:3}"
    name+=$head$byte
    rest=${rest:3}
  done
  name+=$rest
  escaped=${name%/}
}

# no_twins NAME SOURCE DEST RSYNC...: refuses two names of the SOURCE that are one in the DEST, as it ignores
# case, or a dot at the end
no_twins() {
  local name=$1 source=$2 dest=$3 files odd=() id file other i j
  local -A there=() ids=() same=()
  shift 3
  # What rsync would copy to where there is nothing
  mapfile -t files < <({ patterns | "$@" --dry-run --8-bit-output --out-format=%n -- "$source" /proc/none/ 2> /dev/null ||
    (($? == 24)); } && echo /ok)
  ((${#files[@]})) && [[ ${files[-1]} == /ok ]] || {
    refuse "$name" "what was copied cannot be listed, and nothing is deleted"; return 1
  }
  unset "files[-1]"
  for i in "${!files[@]}"; do
    [[ ${files[i]} != @(*/|*'\#'*) ]] || unescape "files[i]"
  done
  # Names that the target lists are not one, though hard links have one inode. So at most one of two is listed
  while IFS= read -rd '' file; do there[$file]=1; done < <(find "$dest" -mindepth 1 -printf '%P\0' 2> /dev/null)
  for i in "${!files[@]}"; do [[ ${files[i]} == . || -n ${there[${files[i]}]-} ]] || odd+=("$i"); done
  ((${#odd[@]})) || return 0
  while IFS= read -rd '' id && IFS= read -rd '' file; do ids[$file]=$id; done < <(
    cd "$dest" && printf '%s\0' "${files[@]}" | xargs -0 stat --printf '%d:%i\0%n\0' -- 2> /dev/null
  )
  for i in "${!files[@]}"; do
    id=${ids[${files[i]}]-}
    [[ -z $id ]] || same[$id]+=" $i"
  done
  for i in "${odd[@]}"; do
    file=${files[i]} id=${ids[${files[i]}]-}
    [[ -n $id ]] || continue
    for j in ${same[$id]}; do
      other=${files[j]}
      # -ef follows links, and one to the other is not the same
      [[ $i != "$j" && (-L $source$file || -L $source$other || ! $source$file -ef $source$other) ]] || continue
      refuse "$name" "in the target, $(printf '%q is %q' "$file" "$other"), and one of them is lost. Nothing is deleted"
      return 1
    done
  done
}

# writable PATH: makes the directories in it so, and the PATH if it is one: in others, nothing can be deleted
writable() {
  # At once, if find could not go on in it else
  find "$1" -xdev -type d \( ! -perm -u=rx -exec chmod u+rwx -- {} \; -o ! -perm -u=w -exec chmod u+w -- {} + \) 2> /dev/null || true
}

# mirror NAME: makes its backup the same. What is to be deleted may be all that there is of what could not
# be copied, as when a file was moved. So that is left to a second run, if the first one copied all. And as
# that one copies too, what replaces a directory, it only moves what it deletes, until it has ended.
mirror() {
  local source=${SOURCES[$1]} dest=$TARGET/$1 pattern caches trash kept status=0
  # During, and not after: if the target ignores case, what was `a` and is `A` now is found there, is not
  # copied, and then deleted as `a`. So it is copied again
  local delete=(--delete-during) rsync=() say=()
  local failed="not all was copied, and nothing deleted"
  local OPTIONS
  options_for "$dest"
  PATTERNS=()
  if [[ -d $source ]]; then
    ((EXCLUDE_CACHES == 0)) || find_caches "$source"
    for pattern in "${EXCLUDES[@]}"; do OPTIONS+=("--exclude=$pattern"); done
    # Else what is left out now would stay in the backup, and not be seen
    ((${#EXCLUDES[@]} + EXCLUDE_CACHES == 0)) || delete+=(--delete-excluded)
    source+=/ dest+=/
  fi
  caches=${#PATTERNS[@]}
  # Without HOME, as ~/.popt can add options
  rsync=(env -u HOME rsync "${OPTIONS[@]}" --from0 --exclude-from=-)
  if ((DRY_RUN)); then
    run "${rsync[@]}" "${delete[@]}" --dry-run --itemize-changes -- "$source" "$dest" || status=$?
  else
    ((VERBOSE == 0)) || say=(--verbose --human-readable)
    # To replace a directory is to delete it
    [[ ! -d $source ]] || find_replaced "$source" "$dest"
    run "${rsync[@]}" "${say[@]}" -- "$source" "$dest" || status=$?
    if [[ $status == @(0|24) && -d $source ]]; then
      PATTERNS=("${PATTERNS[@]:0:caches}")
      no_twins "$1" "$source" "$dest" "${rsync[@]}" || return 0
      still_mounted "$1" || return 0
      writable "$dest" # the run sets the modes again
      # In the backup, so that it is on the same disk. If it stays, it is deleted by the next run
      trash=.rsync-backup.$EPOCHSECONDS.$$
      # Else rsync sets the modes before it is done, and that of a directory in the trash too
      delete+=(--no-inc-recursive --backup "--backup-dir=$trash" "--filter=protect /$trash/")
      kept="what was deleted is in $(printf %q "$dest$trash")"
      status=0 failed="not all was copied"
      run "${rsync[@]}" "${say[@]}" "${delete[@]}" -- "$source" "$dest" || status=$?
      if [[ $status != @(0|24) ]]; then
        [[ ! -d $dest$trash ]] || failed+=", and $kept"
      elif [[ -d $dest$trash ]]; then
        still_mounted "$1" "$kept" || return 0
        PATTERNS=() failed="not all was deleted: $(printf %q "$dest$trash")"
        # If the source cannot be written, neither can its backup now
        chmod u+rwx -- "$dest" 2> /dev/null || true
        writable "$dest$trash"
        run rm -rf --one-file-system -- "$dest$trash" || status=1
        chmod --reference="$source" -- "$dest" 2> /dev/null || true
        touch -r "$source" -- "$dest" || true
      fi
    fi
  fi
  case $status in
    0) ;;
    24) warn "some files went while they were copied: '${GIVEN[$1]}'" ;;
    # of a signal that rsync alone got
    20) SIGNAL=INT && interrupted ;;
    *)
      refuse "$1" "$failed (status $status)"
      return
      ;;
  esac
  DONE=$((DONE + 1))
}

back_up() {
  local name doing="backing up"
  ((DRY_RUN == 0)) || doing="would back up"
  for name in "${NAMES[@]}"; do
    can_mirror "$name" || continue
    printf '%s  %q  ->  %q\n' "$doing" "${GIVEN[$name]}" "$TARGET/$name"
    mirror "$name"
  done
}

# What is in the target and is no backup of a PATH.
find_extra() {
  local entry name
  for entry in "$TARGET"/*; do
    [[ ${entry##*/} != lost+found ]] || continue # the file system's
    for name in "${NAMES[@]}"; do
      # -ef: if the target ignores case, `Music` is the backup of `music`
      [[ $entry != "$TARGET/$name" && (-L $entry || ! $entry -ef $TARGET/$name) ]] || continue 2
    done
    EXTRA+=("$entry")
  done
}

prune() {
  local entry EXTRA=()
  same_target
  find_extra
  ((${#EXTRA[@]})) || return 0
  if ((PRUNE && (FAILED || DONE == 0))); then
    warn "nothing is pruned, as not all was backed up"
    PRUNE=0
  fi
  PATTERNS=()
  read_mounts
  for entry in "${EXTRA[@]}"; do
    if ((PRUNE == 0)); then
      printf 'not of a PATH, kept  %q\n' "$entry"
    elif is_mounted "$entry" || mounted_in "$entry"; then
      err "not removed: $(printf %q "$entry"): something is mounted in it"
      FAILED=$((FAILED + 1))
    elif ((DRY_RUN)); then
      printf 'would remove  %q\n' "$entry"
    elif writable "$entry" && run rm -rf --one-file-system --preserve-root=all -- "$entry"; then
      printf 'removed  %q\n' "$entry"
    else
      err "could not remove $(printf %q "$entry")"
      FAILED=$((FAILED + 1))
    fi
  done
}

main() {
  local mount what="backed up"
  parse_args "$@"
  find_paths
  find_target
  find_homes
  cd / # find fails if it cannot return to where it was started
  read_mounts
  note_mounts
  find_absent
  check_places
  for mount in "${ABSENT[@]}"; do
    ! within "$TARGET" "$mount" || fail "$(printf %q "$mount") is not mounted"
  done
  lock
  back_up
  prune
  ((DRY_RUN == 0)) || what="would be backed up"
  echo "$DONE $what, $SKIPPED skipped, $FAILED failed"
  ((DONE > 0 && FAILED == 0))
}

main "$@"
