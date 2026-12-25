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

finish
