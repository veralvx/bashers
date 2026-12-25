#!/usr/bin/env bash
# clean-caches.sh -- find and remove cache directories under a starting point.
#
#     clean-caches.sh ~/code                     # dry run is NOT the default
#     clean-caches.sh -n ~/code                  # show what would go
#     clean-caches.sh --paths node_modules ~/code
#
# IT DELETES BY EVIDENCE, NOT BY NAME. A directory qualifies when it holds a
# CACHEDIR.TAG whose first 43 bytes are the Cache Directory Tagging
# Specification's signature. The spec is explicit about why the signature is
# there: "to avoid the chance of an unrelated file named CACHEDIR.TAG being
# mistakenly interpreted as a cache directory tag".
#
# That reasoning is load-bearing for a DELETER in a way it is not for a backup
# tool. `target` is a Rust build directory and also an ordinary word for a
# folder of things you are aiming at; `cache`, `build` and `dist` are worse.
# Cargo, fontconfig, Mozilla and a growing list write the tag; when a directory
# carries it, its own creator has said it is regenerable.
#
# --paths ADDS NAME MATCHING, and is deliberately opt-in. node_modules carries
# no tag and never will, so there has to be a way to say so -- but saying it is
# a decision the operator makes per invocation, not a default this script
# applies to a home directory it has never seen.
#
# tools/rsync-backup.sh is the sibling this borrows from: same flag shapes,
# same signal handling, same refusal to act on a guess.
set -euo pipefail

PROGRAM=${0##*/}
readonly CACHEDIR_SIGNATURE='Signature: 8a477f597d28d172789f06886806bc55'

warn() { printf '%s: warning: %s\n' "$PROGRAM" "$*" >&2; }
note() { printf '%s\n' "$*"; }
die() {
  printf '%s: error: %s\n' "$PROGRAM" "$*" >&2
  exit 2
}

usage() {
  # Found by shape: once wrapped, the file opens with `set -o` lines.
  awk '/^#!/ { next } /^#/ { found = 1; sub(/^# ?/, ""); print; next } found { exit }' "$0"
  cat << 'EOF'

  -n, --dry-run          list what would be removed and remove nothing.
  -p, --paths NAME       also treat a directory with this exact NAME as a
                         cache, tag or no tag. Repeatable. Matched against the
                         directory's own name, never a path fragment.
  -x, --one-file-system  do not descend into other mounted filesystems.
  -q, --quiet            print only the summary.
  -h, --help             this text.

Exit status: 0 finished; 1 something could not be read or removed; 2 rejected
before anything was touched.
EOF
  exit 0
}

# CANCELLING STOPS THE RUN. Same shape as rsync-backup's handler and for the
# same reason: without it, SIGINT reaches only whatever `rm` is executing, that
# one dies, and the loop cheerfully continues to the next directory -- so the
# operator has to interrupt once per remaining cache while deletions carry on.
interrupted=0
signal_number=0
on_signal() {
  signal_number=$1
  interrupted=1
  note ""
  warn "interrupted by SIG$2 -- removing nothing further"
}
trap 'on_signal 2 INT' INT
trap 'on_signal 15 TERM' TERM
trap 'on_signal 1 HUP' HUP

dry_run=0
quiet=0
one_fs=0
declare -a NAMES=()
declare -a ROOTS=()

add_name() {
  local n=$1
  [ -n "$n" ] || die "--paths was given an empty value"
  # A NAME, NOT A PATTERN OR A PATH. Accepting `*` or `/` here would turn a
  # typo into a much larger deletion than the operator pictured, and there is
  # no case where "delete every directory matching this glob" is safer than
  # naming them.
  case "$n" in
    */* | *'*'* | *'?'* | *'['*) die "--paths takes a directory NAME, not a path or pattern: '$n'" ;;
    . | ..) die "--paths cannot be '$n'" ;;
  esac
  NAMES+=("$n")
}

while [ $# -gt 0 ]; do
  case "$1" in
    *=*)
      case "$1" in
        -p=* | --paths=*)
          add_name "${1#*=}"
          shift
          continue
          ;;
        -*)
          key=${1%%=*}
          val=${1#*=}
          shift
          set -- "$key" "$val" "$@"
          continue
          ;;
      esac
      ;;
  esac
  case "$1" in
    -h | --help) usage ;;
    -n | --dry-run)
      dry_run=1
      shift
      ;;
    -q | --quiet)
      quiet=1
      shift
      ;;
    -x | --one-file-system)
      one_fs=1
      shift
      ;;
    -p | --paths)
      [ $# -ge 2 ] || die "$1 needs a value"
      # Taking `-n` for the name would turn a dry run into a real one.
      case "$2" in
        -*) die "$1 needs a value, not the option '$2'; for a directory of that name: $1=$2" ;;
      esac
      add_name "$2"
      shift 2
      ;;
    --)
      shift
      while [ $# -gt 0 ]; do
        ROOTS+=("$1")
        shift
      done
      ;;
    -*) die "unknown option: $1  (try --help)" ;;
    *)
      ROOTS+=("$1")
      shift
      ;;
  esac
done

[ "${#ROOTS[@]}" -gt 0 ] || die "give at least one directory to search  (try --help)"

command -v find > /dev/null 2>&1 || die "find is not on PATH"

# EVERY ROOT IS CHECKED BEFORE ANY IS TOUCHED, so a typo in the third argument
# does not surface after the first two have been emptied.
declare -a CHECKED=()
for root in "${ROOTS[@]}"; do
  [ -e "$root" ] || die "no such path: $root"
  [ -d "$root" ] || die "not a directory: $root"
  # $(...) drops it, and the directory cleaned would be another. readlink adds one.
  [[ $(
    readlink -m -- "$root"
    printf x
  ) != *$'\n\nx' ]] || die "a name that ends in a newline is not supported: $root"
  resolved=$(readlink -m -- "$root") || die "cannot resolve: $root"

  # THE REFUSALS. Each of these is a path where a recursive delete is a
  # different kind of event from the one the operator intended.
  case "$resolved" in
    / | /nix | /nix/store | /boot | /etc | /usr | /var | /bin | /sbin | /lib | /lib64 | /dev | /proc | /sys | /run)
      die "refusing to search $resolved -- that is a system root, not a place caches are cleaned from"
      ;;
  esac
  # /nix/store is immutable and its contents are not this script's to judge;
  # anything under it is refused for the same reason.
  case "$resolved" in
    /nix/store/*) die "refusing to search inside /nix/store" ;;
  esac
  CHECKED+=("$resolved")
done

find_args=()
rm_args=(-rf)
if [ "$one_fs" -eq 1 ]; then
  find_args+=(-xdev)
  # find prints a mount point without entering it, and rm would empty it, or one
  # inside a cache; --preserve-root=all covers the first.
  rm_args+=(--one-file-system --preserve-root=all)
fi

# TAGGED DIRECTORIES, FOUND BY THEIR TAG. -print0 throughout, because a cache
# path containing a newline is not hypothetical on a machine that has ever
# unpacked a hostile archive.
unread=0
tagged=()
while IFS= read -r -d '' tag; do
  [ "$(head -c 43 -- "$tag" 2> /dev/null)" = "$CACHEDIR_SIGNATURE" ] || continue
  tagged+=("${tag%/CACHEDIR.TAG}")
done < <(find "${CHECKED[@]}" ${find_args[@]+"${find_args[@]}"} -type f -name CACHEDIR.TAG -print0)
wait "$!" || unread=1 # find has said what

# NAMED DIRECTORIES, if any were asked for. -prune stops the walk descending
# INTO a match: a node_modules inside a node_modules is already going with its
# parent, and listing both would report a count nobody can reconcile.
named=()
if [ "${#NAMES[@]}" -gt 0 ]; then
  name_args=()
  for n in "${NAMES[@]}"; do
    [ "${#name_args[@]}" -eq 0 ] || name_args+=(-o)
    name_args+=(-name "$n")
  done
  while IFS= read -r -d '' d; do
    named+=("$d")
  done < <(find "${CHECKED[@]}" ${find_args[@]+"${find_args[@]}"} -type d \( "${name_args[@]}" \) -prune -print0 2> /dev/null)
  # What it could not read, the first search has said: they walk the same trees.
fi

# DEDUPLICATED, because a directory can be both tagged and named, and removing
# it twice would report a failure on the second attempt.
declare -A seen=()
declare -a candidates=()
for d in ${tagged[@]+"${tagged[@]}"} ${named[@]+"${named[@]}"}; do
  [ -n "${seen[$d]:-}" ] && continue
  seen[$d]=1
  candidates+=("$d")
done

# NESTED TARGETS ARE DROPPED, and this was a real disagreement between the two
# modes rather than a tidiness question. A --paths name can match INSIDE a
# tagged directory -- a node_modules within a Cargo target, say. Both were
# selected, so the dry run promised two removals while the real run reported
# one: the parent takes the child with it, and the loop's [ -d ] re-check
# quietly skips the child. A dry run that overstates what will happen is worse
# than no dry run, because it is the output someone approves before the real
# one.
#
# COMPARED AGAINST EVERY KEPT PARENT, not merely the last one -- which the
# first version of this did, and got wrong. Sorting does put a parent before
# its children, but not necessarily ADJACENT to them: with /a/cache,
# /a/cache-old and /a/cache/inner, a C-locale sort orders cache, cache-old,
# cache/inner, so by the time cache/inner is examined the last kept entry is
# cache-old and the child survives the check. Caught by a fixture with siblings
# sharing a prefix; a single-parent comparison passes the obvious test and
# fails that one.
#
# The trailing slash in the pattern is what keeps /a/cache from swallowing
# /a/cache-old: the match must land on a path boundary, not mid-name.
# BOTH CONSTRUCTS BELOW ARE AVAILABLE HERE, checked rather than assumed, since
# this ships as a writeShellApplication rather than as a script someone runs
# with whatever shell they have: `mapfile -d` needs bash 4.4 and the packaged
# runtimeShell is bash 5.3, and `sort -z` is a GNU extension present in the
# coreutils that nix/packages.nix declares in runtimeInputs.
#
# NUL-DELIMITED THROUGH THE SORT, and this replaced a `printf '%s\n' ... |
# sort` that was correct-looking and wrong. A directory name may contain a
# NEWLINE -- rare, but this is a deleter, and the walk above is -print0
# precisely because such a path is possible. Feeding those paths through a
# newline-delimited sort SPLIT one entry into two: the fixture produced a bare
# "line", a relative path that nothing above validated. Verified before and
# after with a directory literally named new\nline.
sorted=()
if [ "${#candidates[@]}" -gt 0 ]; then # printf prints one empty name for none
  mapfile -d '' -t sorted < <(printf '%s\0' "${candidates[@]}" | LC_ALL=C sort -z)
fi
targets=()
nested=0
for d in ${sorted[@]+"${sorted[@]}"}; do
  inside=0
  for parent in ${targets[@]+"${targets[@]}"}; do
    case "$d" in
      "$parent"/*)
        inside=1
        break
        ;;
    esac
  done
  if [ "$inside" -eq 1 ]; then
    nested=$((nested + 1))
    continue
  fi
  targets+=("$d")
done

if [ "${#targets[@]}" -eq 0 ] && [ "$interrupted" -eq 0 ]; then
  note "no cache directories found under: ${CHECKED[*]}"
  exit "$unread"
fi

removed=0
failed=0
for d in "${targets[@]}"; do
  [ "$interrupted" -eq 1 ] && break
  # RE-CHECKED AT REMOVAL TIME. The walk and the delete are separate moments,
  # and a parent going first can take a child with it -- removing an absent
  # directory is not a failure worth reporting.
  [ -d "$d" ] || continue
  # PRINTED WITH %q, so a path is one line and an unusual one is visible as
  # such. A directory name may contain a newline; printed raw it wraps and the
  # tail looks like a second, shorter target -- on a dry run, that is a preview
  # someone approves believing it says something it does not. %q escapes it
  # instead, and leaves ordinary paths untouched.
  if [ "$dry_run" -eq 1 ]; then
    [ "$quiet" -eq 1 ] || printf 'would remove  %q\n' "$d"
    removed=$((removed + 1))
    continue
  fi
  if rm "${rm_args[@]}" -- "$d"; then
    [ "$quiet" -eq 1 ] || printf 'removed  %q\n' "$d"
    removed=$((removed + 1))
  else
    warn "could not remove: $(printf '%q' "$d")"
    failed=$((failed + 1))
  fi
done

if [ "$interrupted" -eq 1 ]; then
  note "interrupted -- $removed of ${#targets[@]} handled"
  exit $((128 + signal_number))
fi

if [ "$dry_run" -eq 1 ]; then
  note "dry run: $removed cache director$([ "$removed" -eq 1 ] && printf 'y' || printf 'ies') would be removed"
else
  note "$removed removed, $failed failed"
fi

[ "$failed" -eq 0 ] && [ "$unread" -eq 0 ] || exit 1
