#!/usr/bin/env bash
# compresspdf, as installed, on a PDF of a page of text and a page of noise. Needs gs and pdftotext.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

cd "$WORK"
cat > page.ps << 'PS'
%!PS
/Helvetica findfont 24 scalefont setfont
72 700 moveto (selectable words) show showpage
gsave 72 72 translate 250 250 scale
/s 1500 string def
1500 1500 8 [1500 0 0 1500 0 0] { 0 1 1499 { s exch rand 256 mod put } for s } image
grestore showpage
PS
gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite -dEncodeGrayImages=false -sOutputFile=in.pdf page.ps
size() { stat -c %s "$1"; }
before=$(sha256sum < in.pdf)

check "with no cap, a smaller PDF" exits 0 compresspdf in.pdf
check "beside the input" test "$(size in-compressed.pdf)" -lt "$(size in.pdf)"
check "the text is still text" sh -c 'pdftotext in-compressed.pdf - | grep -q "selectable words"'

check "one that fits is copied" exits 0 compresspdf in.pdf -t 5MB -o fits.pdf
check "as it is" cmp in.pdf fits.pdf

check "a cap that needs pages as images" exits 0 compresspdf in.pdf -t 60k -o small.pdf
check "is kept" test "$(size small.pdf)" -le 60000
check "one that the first guess exceeds" exits 0 compresspdf in.pdf -t 45k -o smaller.pdf
check "is kept too" test "$(size smaller.pdf)" -le 45000
check "both pages are there" test "$(gs -q -dNODISPLAY -dNOSAFER -c '(small.pdf) (r) file runpdfbegin pdfpagecount = quit')" = 2

check "a cap nothing reaches is a failure" exits 1 compresspdf in.pdf -t 100 -o never.pdf
check "which says so" says "target unreachable"

check "the input is not overwritten" exits 2 compresspdf in.pdf -o ./in.pdf
check "a size it cannot read" exits 2 compresspdf in.pdf -t 2XB
check "no input" exits 2 compresspdf

# Ghostscript makes an empty PDF of what it cannot read.
echo no > no.pdf
gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite -sOwnerPassword=a -sUserPassword=b -sOutputFile=locked.pdf page.ps
for bad in no locked; do
  check "$bad.pdf cannot be read" exits 1 compresspdf "$bad.pdf"
  check "$bad.pdf, with a cap" exits 1 compresspdf "$bad.pdf" -t 2
  check "$bad.pdf gives no output" test ! -e "$bad-compressed.pdf"
done
head -c 1000000 in.pdf > cut.pdf
check "a damaged one gives what is left" exits 0 compresspdf cut.pdf
check "and says that some is not" says damaged
exits 0 compresspdf in.pdf
# shellcheck disable=SC2016  # $1 is the inner shell's
check "a sound one says no such thing" sh -c '! grep -q damaged "$1"' sh "$WORK/.log"

# Smaller already than what Ghostscript makes of it.
cat > tiny.pdf << 'PDF'
%PDF-1.4
1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 99 99]>>endobj
trailer<</Root 1 0 R>>
PDF
check "one it would only make larger" exits 0 compresspdf tiny.pdf
check "is no larger" test "$(size tiny-compressed.pdf)" -le "$(size tiny.pdf)"
check "the input is unchanged" test "$(sha256sum < in.pdf)" = "$before"
check "no workspace is left" test -z "$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'compresspdf.*')"

for name in @x.pdf %x.pdf -x.pdf; do
  cp tiny.pdf "./$name"
  check "a file named $name" exits 0 compresspdf -- "$name"
  check "gives its PDF" test -s "./${name%.pdf}-compressed.pdf"
done

mkdir -p tmp/compresspdf.{d,abcdef,ghijkl}
echo mine > tmp/compresspdf.d/notes
echo $$ > tmp/compresspdf.abcdef/.pid
(exit 0) &
echo $! > tmp/compresspdf.ghijkl/.pid
wait
cp -r tmp/compresspdf.ghijkl tmp/compresspdf.mnopqr
touch -d '2 hours ago' tmp/compresspdf.{d,abcdef,ghijkl}
TMPDIR=$PWD/tmp exits 0 compresspdf in.pdf -o reaped.pdf
check "a workspace whose run died is removed" test ! -e tmp/compresspdf.ghijkl
check "not one of this hour, whose process another container can hold" test -d tmp/compresspdf.mnopqr
check "one in use is not" test -d tmp/compresspdf.abcdef
check "nor a directory of the user's" test -f tmp/compresspdf.d/notes

finish
