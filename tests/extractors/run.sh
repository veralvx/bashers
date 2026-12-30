#!/usr/bin/env bash
# unzip-files, unrar-files and untar-files, as installed.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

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
check "unrar-files gives G.RAR to unrar" sh -c '! grep -q "7zz: command not found" log'

check "unzip-files runs 7-Zip itself, not p7zip" sh -c "! grep -q p7zip '$(command -v unzip-files)'"

# 7-Zip and unrar expand * and ? themselves.
mkdir "$WORK/wild"
cd "$WORK/wild"
echo 1 > first && echo 2 > second
zip -q 'What?.zip' first
zip -q Whats.zip second
check "a ? in a name" exits 0 unzip-files
check "is no pattern" test -f 'What?/first' -a ! -e 'What?/second'
zip -q 'Bad?.zip' first && echo no > Bads.zip
check "nor is it when it is checked" exits 2 unzip-files
check "which would be of both" test -f 'Bad?/first'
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

mkdir -p "$WORK/link/t/sub"
cd "$WORK/link"
echo x > t/f && ln -s f t/same && ln -s ../f t/sub/up
(cd t && zip -qry ../up.zip . && rm sub/up && zip -qry ../same.zip .)
rm -r t
check "a link beside its target" exits 2 unzip-files
check "is extracted" test -L same/same -a -f same/same
check "one that goes up is refused" says "Dangerous link path"
check "and leaves nothing" test "$(find . -mindepth 1 -maxdepth 1 | sort | xargs)" = "./same ./same.zip ./up.zip"

mkdir "$WORK/none"
cd "$WORK/none"
check "no archive is an error" exits 1 unzip-files
check "an unknown option" exits 2 unzip-files -x
check "anything after one" exits 2 unzip-files -n -x

# In 7-Zip's -o a * is the archive's name.
mkdir "$WORK/a*b"
cd "$WORK/a*b"
zip -qj Foo.zip "$WORK/wild/first"
check "a * in the directory's path" exits 0 unzip-files
check "is no pattern either" test -f Foo/first

# As from the Nix store. A directory is moved to another parent only if it can be written.
mkdir "$WORK/locked"
cd "$WORK/locked"
mkdir -p t/sub && echo x > t/sub/f && chmod 555 t/sub t
tar -C t -cf ro.tar .
check "a read-only tree" exits 0 untar-files
check "stays read-only" test -f ro/sub/f -a "$(stat -c %a ro ro/sub | xargs)" = "555 555"
tar -C t -cf bad.tar . && mkdir -p u && echo f > u/sub && tar -C u -rf bad.tar sub
check "one that fails" exits 2 untar-files
check "is removed all the same" test -z "$(find . -maxdepth 1 -name '.untar-files.*')"
chmod -R u+w .

mkdir "$WORK/real"
cd "$WORK/real"
echo text > f.txt
python3 "$HERE/../compressman/mkrar.py" 'B [1].rar' f.txt
check "a real RAR" exits 0 unrar-files
check "is extracted" cmp f.txt 'B [1]/f.txt'

# As on a FAT stick of another user. The script itself, by its name.
mkdir "$WORK/nochmod"
cd "$WORK/nochmod"
zip -qj Foo.zip "$WORK/wild/first"
ln -s "$HERE/../../tools/unzip-files.sh" unzip-files
stub chmod <<< 'exit 1'
PATH="$WORK/stubs:$PATH" check "where chmod is refused" exits 0 ./unzip-files
check "it extracts all the same" test -f Foo/first -a -z "$(find . -name '.unzip-files.*')"

finish
