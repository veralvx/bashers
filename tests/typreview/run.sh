#!/usr/bin/env bash
# typreview: the script itself, with the real typst and a stub in place of Zathura, which wants a
# display.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
TYPREVIEW=${TYPREVIEW:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/typreview.sh}

cd "$WORK"
export WORK
# ends as the viewer's window closing would, once a second version of the PDF is there. It goes on
# editing: typst writes the first PDF before it starts to watch, and misses a change made between.
stub zathura << 'S'
echo "$1" > "$WORK/shown"
cp "$1" "$WORK/first.pdf"
for _ in $(seq 60); do
  echo "= Changed, and longer than before" >> "$WORK/doc.typ"
  sleep 1
  cmp -s "$1" "$WORK/first.pdf" || exit "${ZATHURA_EXIT:-0}"
done
exit 9
S
PATH=$WORK/stubs:$PATH
leftovers() { find /dev/shm "${XDG_RUNTIME_DIR:-/tmp}" -maxdepth 1 -name 'typreview_*' 2> /dev/null; }

echo "= One" > doc.typ
check "the viewer sees a change, and closing it ends the preview" exits 0 "$TYPREVIEW" doc.typ
check "it was given a PDF named after the document" test "$(basename "$(cat shown)")" = doc.pdf
check "nothing is written beside the document" test ! -e doc.pdf
check "the watcher is gone" test -z "$(pgrep -f "typst watch.*$WORK/doc.typ")"
check "no directory is left" test -z "$(leftovers)"
check "the viewer's failure is the exit status" exits 3 env ZATHURA_EXIT=3 "$TYPREVIEW" doc.typ

rm shown
echo '#let' > bad.typ
check "a document that does not compile" exits 1 "$TYPREVIEW" bad.typ
check "opens no viewer" test ! -e shown
check "and leaves no directory" test -z "$(leftovers)"
check "--help" exits 0 "$TYPREVIEW" --help
check "is the usage" says "Usage: typreview"
check "no document" exits 1 "$TYPREVIEW"
check "a document that is not there" exits 1 "$TYPREVIEW" none.typ
check "two documents" exits 1 "$TYPREVIEW" doc.typ bad.typ

finish
