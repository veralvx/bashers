#!/usr/bin/env bash
# unzip-files, unrar-files and untar-files, as installed.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Upper-case extensions, and a colon in a tar's name.
u=$WORK/tar
mkdir -p "$u/in"
cd "$u"
echo x > in/f
tar -czf A.TAR.GZ in
tar --force-local -czf 'x: y.tar.gz' in
check "untar-files runs" untar-files
check "untar-files names A.TAR.GZ's directory A" test -f A/in/f
check "untar-files takes a colon" test -f 'x: y/in/f'
mkdir "$WORK/zip"
cd "$WORK/zip"
cp "$u/A.TAR.GZ" .
(cd "$u" && zip -qr "$WORK/zip/B.ZIP" in)
check "unzip-files runs" unzip-files
check "unzip-files leaves TAR.GZ to untar-files" test ! -e A.TAR -a ! -e A
check "unzip-files takes B.ZIP" test -f B/in/f
# Not a RAR: the point is which program is asked.
mkdir "$WORK/rar"
cd "$WORK/rar"
echo no > G.RAR
unrar-files > log 2>&1 || true
check "unrar-files gives G.RAR to unrar" sh -c '! grep -q "7z: command not found" log'

# 7-Zip and unrar expand * and ? themselves.
mkdir "$WORK/wild"
cd "$WORK/wild"
echo 1 > first && echo 2 > second
zip -q 'What?.zip' first
zip -q Whats.zip second
check "a ? in a name" exits 0 unzip-files
check "is no pattern" test -f 'What?/first' -a ! -e 'What?/second'
echo no > 'W*.rar'
check "one unrar would expand" exits 1 unrar-files
check "is refused" says "rename it"

mkdir "$WORK/order"
cd "$WORK/order"
echo x > f
zip -q a.zip f && zip -q c.zip f && echo no > b.zip
check "-n" exits 0 unzip-files -n
check "extracts nothing" test ! -e a
check "one archive is bad" exits 2 unzip-files
check "those before it are extracted" test -f a/f
check "it leaves no directory" test ! -e b
check "and ends the run" test ! -e c
rm b.zip
echo mine > a/f
check "a directory that exists" exits 1 unzip-files
check "is not written to" test "$(cat a/f)" = mine
check "and does not end the run" test -f c/f

# It lists, and does not extract: `d` is a file, then a directory.
mkdir "$WORK/half"
cd "$WORK/half"
echo f > d && tar -cf h.tar d && rm d && mkdir d && echo x > d/x && tar -rf h.tar d/x && rm -r d
check "an extraction that fails" exits 2 untar-files
check "leaves nothing" test "$(find . -mindepth 1)" = ./h.tar

mkdir "$WORK/none"
cd "$WORK/none"
check "no archive is an error" exits 1 unzip-files
check "an unknown option" exits 2 unzip-files -x
check "anything after one" exits 2 unzip-files -n -x

finish
