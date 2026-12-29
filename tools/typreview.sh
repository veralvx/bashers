#!/usr/bin/env bash
# typreview: preview a Typst document in Zathura, recompiled as it changes. docs/tools.md

# First: one before 4.4 would stop at inherit_errexit without saying why. And before 5.3, `wait -n`
# can miss a viewer that a signal ended at once, and wait for the watcher alone.
if ((BASH_VERSINFO[0] < 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] < 3))); then
  echo "Error: typreview requires Bash 5.3 or newer." >&2
  exit 1
fi

set -euo pipefail
shopt -s inherit_errexit

WORK_DIR=""

usage() {
  cat << 'USAGE'
Usage: typreview [--root <path>] [--] <filename.typ>

Preview a Typst document in Zathura, recompiled as it changes.

  --root <path>  the project's root, as typst's own --root: without it, a document can use only
                 the files of its own directory and below
  -h, --help     show this help
USAGE
}

die() {
  printf 'Error: %s\n' "$1" >&2
  exit 1
}

# shellcheck disable=SC2329  # the EXIT trap's
cleanup() {
  # What fails here must not keep the rest from ending.
  set +e
  # A second signal would leave the viewer and the directory. This takes two seconds at most.
  trap '' HUP INT TERM

  # Asked of the shell, not kept in variables: a signal can come between a start and its `$!`, and
  # the id of a job that has ended can be another process's.
  local jobs
  jobs=$(jobs -pr)
  # shellcheck disable=SC2086  # one id a word, here and below
  [[ -z $jobs ]] || kill $jobs 2> /dev/null
  # Before the wait: SIGKILL may be close behind the signal (docs/tools.md).
  [[ -z $WORK_DIR ]] || rm -rf -- "$WORK_DIR"
  for _ in {1..10}; do
    jobs=$(jobs -pr)
    [[ -n $jobs ]] || break
    sleep 0.2
  done
  # shellcheck disable=SC2086
  [[ -z $jobs ]] || kill -9 $jobs 2> /dev/null
  wait 2> /dev/null # or it reports each that was killed
  # typst may have written while the directory was being removed.
  [[ ! -d $WORK_DIR ]] || rm -rf -- "$WORK_DIR"
}

# remove_abandoned BASE: the directories of runs that SIGKILL ended. A run marks its directory once it
# has locked it, and its children hold the lock too: a marked one that is not locked is nobody's.
remove_abandoned() {
  local dir
  for dir in "$1"/typreview_??????; do
    [[ -d $dir && ! -L $dir && -O $dir && -f $dir/.typreview ]] || continue
    # In a subshell, whose end closes the descriptor.
    (exec 9< "$dir" && flock --nonblock 9 && rm -rf -- "$dir") || true
  done 2> /dev/null # another run may remove the same one
}

main() {
  local target_file="" root_dir=""
  while (($# > 0)); do
    case $1 in
      -h | --help)
        usage
        exit 0
        ;;
      --root)
        (($# >= 2)) || die "--root requires a path argument."
        root_dir=$2
        shift
        ;;
      --root=*) root_dir=${1#*=} ;;
      --)
        shift
        break
        ;;
      -*) die "Unknown flag '$1'" ;;
      *)
        [[ -z $target_file ]] || die "Multiple input files not supported. Extra argument: '$1'"
        target_file=$1
        ;;
    esac
    shift
  done
  local arg
  for arg in "$@"; do
    [[ -z $target_file ]] || die "Multiple input files not supported. Extra argument: '$arg'"
    target_file=$arg
  done

  if [[ -z $target_file ]]; then
    echo "Error: No input file specified." >&2
    usage >&2
    exit 1
  fi
  [[ -f $target_file ]] || die "File '$target_file' not found."

  local cmd
  for cmd in typst zathura flock; do
    type -P "$cmd" > /dev/null || die "Required command '$cmd' is not installed or not in PATH."
  done

  local abs_path name
  abs_path=$(realpath -- "$target_file")
  name=${abs_path##*/}
  name=${name%.*}

  # In memory: the PDF is written again at every change.
  local base=/dev/shm lock
  [[ -d $base && -w $base ]] || base=${XDG_RUNTIME_DIR:-/tmp}
  remove_abandoned "$base"
  WORK_DIR=$(mktemp -d -- "$base/typreview_XXXXXX")
  exec {lock}< "$WORK_DIR"
  flock "$lock"
  : > "$WORK_DIR/.typreview" # for remove_abandoned

  # A file named only ".typ" has no name left.
  local pdf=$WORK_DIR/${name:-output}.pdf zathura_log=$WORK_DIR/zathura.log
  local typst_args=()
  [[ -z $root_dir ]] || typst_args+=(--root "$root_dir")

  # Once before the viewer, which needs a file to open.
  typst compile "${typst_args[@]}" -- "$abs_path" "$pdf" || die "Initial Typst compilation failed."

  local viewer watcher
  zathura "$pdf" < /dev/null > /dev/null 2> "$zathura_log" &
  viewer=$!
  typst watch "${typst_args[@]}" -- "$abs_path" "$pdf" < /dev/null &
  watcher=$!

  local ended="" status=0
  wait -n -p ended "$viewer" "$watcher" || status=$?

  if [[ $ended == "$watcher" ]]; then
    printf '\n[Preview Ended] Typst watcher exited unexpectedly (Exit Code: %d).\n' "$status" >&2
  elif ((status != 0)); then
    printf '\n[Preview Ended] Zathura exited with error (Exit Code: %d).\n' "$status" >&2
    if [[ -s $zathura_log ]]; then
      echo "--- Zathura Diagnostic Log ---" >&2
      cat -- "$zathura_log" >&2
    fi
  else
    printf '\n[Preview Ended] Zathura viewer closed.\n'
  fi
  exit "$status"
}

trap cleanup EXIT
# The signal again, so that the caller sees what ended the script. The EXIT trap runs first.
for signal in HUP INT TERM; do
  # shellcheck disable=SC2064  # $signal is this one's now
  trap "trap - $signal; kill -s $signal \$\$" "$signal"
done
main "$@"
