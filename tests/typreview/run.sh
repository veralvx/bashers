#!/usr/bin/env bash
# typreview: the script itself, with the real typst and a stub in place of Zathura, which wants a
# display.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
TYPREVIEW=${TYPREVIEW:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/typreview.sh}

cd "$WORK"
export WORK
# Every pattern has $WORK in it: a preview of the user's, or another run of this suite, is not ours.
processes="typst (compile|watch).*$WORK|$WORK/stubs/zathura"
unmarked=""
trap 'pkill -9 -f "$processes" || true; [ -z "$unmarked" ] || rm -rf -- "$unmarked"; rm -rf -- "$WORK"' EXIT

# $VIEWER is what it does with the PDF it is given. `edit` ends as the window closing would, once a
# second version of the PDF is there. It goes on editing: typst writes the first PDF before it
# starts to watch, and misses a change made between.
stub zathura << 'S'
echo "$1" > "$WORK/shown"
case ${VIEWER:-edit} in
  edit)
    cp "$1" "$WORK/first.pdf"
    for _ in $(seq 60); do
      echo "= Changed, and longer than before" >> "$EDITED"
      sleep 1
      cmp -s "$1" "$WORK/first.pdf" || exit 0
    done
    exit 9
    ;;
  close) exit 0 ;;
  fail) echo "no display" >&2 && exit 3 ;;
  stay) trap 'touch "$WORK/asked"; exit 0' TERM && while :; do sleep 0.1; done ;;
  stubborn) trap "" TERM && while :; do sleep 0.1; done ;;
esac
S
# $COMPILER makes the first compilation last longer, in tenths of a second. $WATCHER is the watcher's exit status. It records the
# directories it writes to.
typst=$(command -v typst)
stub typst << S
for pdf; do :; done
dirname "\$pdf" >> "$WORK/directories"
case \$1 in
  compile) for _ in \$(seq "\${COMPILER:-0}"); do sleep 0.1; done ;;
  watch) [ -z "\${WATCHER-}" ] || exit "\$WATCHER" ;;
esac
exec $typst "\$@"
S
PATH=$WORK/stubs:$PATH
export EDITED=$WORK/doc.typ

# shellcheck disable=SC2329  # `check` calls it, and the next two
no_directories() {
  local dir
  [ -s directories ] || return 1
  while read -r dir; do [ ! -e "$dir" ] || return 1; done < directories
}
# shellcheck disable=SC2329
no_processes() { ! pgrep -f "$processes"; }
# ended STATUS: the preview of `start` ends with it
# shellcheck disable=SC2329
ended() { exits "$1" wait "$pid"; }

# start VIEWER: a preview in the background, $pid, once its viewer is open and typst watches. Such a
# job ignores SIGINT unless told not to.
start() {
  rm -f shown asked
  VIEWER=$1 env --default-signal=INT "$TYPREVIEW" doc.typ > background.log 2>&1 &
  pid=$!
  for _ in $(seq 100); do
    [ -e shown ] && pgrep -f "typst watch.*$WORK/doc.typ" > /dev/null && return
    sleep 0.1
  done
  echo "no preview after 10 s" >&2
  cat background.log >&2
}

echo "= One" > doc.typ
check "the viewer sees a change, and closing it ends the preview" exits 0 "$TYPREVIEW" doc.typ
check "which it says" says "Zathura viewer closed"
check "it was given a PDF named after the document" test "$(basename "$(cat shown)")" = doc.pdf
check "nothing is written beside the document" test ! -e doc.pdf
check "the watcher is gone" no_processes
check "no directory is left" no_directories

export VIEWER=fail
check "the viewer's failure is the exit status" exits 3 "$TYPREVIEW" doc.typ
check "and what it said is shown" says "no display"
export VIEWER=stay
check "the watcher's failure is the exit status" exits 7 env WATCHER=7 "$TYPREVIEW" doc.typ
check "which it says" says "Typst watcher exited unexpectedly"
check "and ends the viewer" no_processes
check "and leaves no directory" no_directories

export VIEWER=close
rm shown
echo '#let' > bad.typ
check "a document that does not compile" exits 1 "$TYPREVIEW" bad.typ
check "which it says" says "Initial Typst compilation failed"
check "opens no viewer" test ! -e shown
check "and leaves no directory" no_directories
check "--help" exits 0 "$TYPREVIEW" --help
check "is the usage" says "Usage: typreview"
check "no document" exits 1 "$TYPREVIEW"
check "is the usage too" says "Usage: typreview"
check "a document that is not there" exits 1 "$TYPREVIEW" none.typ
check "which it says" says "'none.typ' not found"
check "two documents" exits 1 "$TYPREVIEW" bad.typ doc.typ
check "which it says" says "Extra argument: 'doc.typ'"
check "two documents, one after --" exits 1 "$TYPREVIEW" bad.typ -- doc.typ
check "which it says" says "Extra argument: 'doc.typ'"
check "an unknown option" exits 1 "$TYPREVIEW" --nosuch doc.typ
check "which it says" says "Unknown flag '--nosuch'"
check "--root without its value" exits 1 "$TYPREVIEW" doc.typ --root
check "which it says" says "--root requires a path"

mkdir -p "a b/c"
echo "= Above" > "a b/above.typ"
echo '#include "../above.typ"' > "a b/c/it's {p}.typ"
check "a document that includes one above it" exits 1 "$TYPREVIEW" "a b/c/it's {p}.typ"
check "with --root, a name with spaces and quotes, and a change in what it includes" \
  exits 0 env VIEWER=edit EDITED="$WORK/a b/above.typ" "$TYPREVIEW" --root "a b" "a b/c/it's {p}.typ"
check "keeps its name" test "$(basename "$(cat shown)")" = "it's {p}.pdf"
check "--root=" exits 0 "$TYPREVIEW" "--root=a b" "a b/c/it's {p}.typ"
echo "= Dash" > -dash.typ
check "a name with a dash, after --" exits 0 "$TYPREVIEW" -- -dash.typ
echo "= No name" > .typ
check "a file named only .typ" exits 0 "$TYPREVIEW" .typ
check "is output.pdf" test "$(basename "$(cat shown)")" = output.pdf

for signal in HUP:129 INT:130 TERM:143; do
  start stay
  kill -s "${signal%:*}" "$pid"
  check "SIG${signal%:*} ends it, with its status" ended "${signal#*:}"
  check "asks the viewer to end" test -e asked
  check "leaves no process" no_processes
  check "and no directory" no_directories
done
# Untrapped, Bash ignores a SIGINT that the command it waits for did not end by.
rm -f shown directories
VIEWER=close COMPILER=10 env --default-signal=INT "$TYPREVIEW" doc.typ > background.log 2>&1 &
pid=$!
until [ -s directories ]; do sleep 0.1; done
kill -s INT "$pid"
check "SIGINT while it compiles ends it" ended 130
check "before a viewer opens" test ! -e shown
check "and leaves no directory then" no_directories

start stubborn
kill "$pid"
sleep 0.5
check "the directory does not wait for a viewer that is slow to end" no_directories
kill "$pid"
check "a second signal then" ended 143
check "does not leave the viewer" no_processes

# at the assignment that follows the viewer's start
cat > at-start << 'S'
set -T
trap 'if [[ $BASH_COMMAND == *=\$! ]]; then touch "$WORK/signalled"; kill $$; fi' DEBUG
S
check "a signal as the viewer starts" exits 143 env VIEWER=stay BASH_ENV="$WORK/at-start" "$TYPREVIEW" doc.typ
check "came then" test -e signalled
check "and does not leave the viewer" no_processes

# SIGKILL to the script alone, then to what it started
start stay
running=$(dirname "$(cat shown)")
kill -9 "$pid"
wait "$pid" 2> /dev/null || true
unmarked=$(mktemp -d "$(dirname "$running")/typreview_XXXXXX")
echo "a thesis" > "$unmarked/notes.txt"
check "a run beside one whose processes live" exits 0 "$TYPREVIEW" doc.typ
check "keeps its directory" test -d "$running"
pkill -9 -f "$processes" || true
sleep 0.3 # the stub's own sleep holds the lock too
check "a run after they are gone" exits 0 "$TYPREVIEW" doc.typ
check "removes it" test ! -e "$running"
check "but not an unmarked one, which a run may be about to lock, or is the user's" test -s "$unmarked/notes.txt"

rm directories
COMPILER=600 "$TYPREVIEW" doc.typ > background.log 2>&1 &
pid=$!
until [ -s directories ]; do sleep 0.1; done
kill -9 "$pid"
wait "$pid" 2> /dev/null || true
pkill -9 -f "$processes" || true
sleep 0.3
check "a run after one that was killed while it compiled" exits 0 "$TYPREVIEW" doc.typ
check "removes that one's directory" no_directories

finish
