#!/usr/bin/env bash
# compresspdf, as installed, on a PDF of a page of text and a page of noise; the script itself where a
# program has a stub. Needs gs, qpdf and poppler's tools.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)/tools/compresspdf.sh

cd "$WORK"
mkdir tmp
export TMPDIR=$PWD/tmp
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
# shellcheck disable=SC2329  # check calls it
text() { pdftotext "$1" - | grep -q "$2"; }
before=$(sha256sum < in.pdf)

check "with no cap, a smaller PDF" exits 0 compresspdf in.pdf
check "beside the input" test "$(size in-compressed.pdf)" -lt "$(size in.pdf)"
check "the text is still text" text in-compressed.pdf "selectable words"

check "one that fits is copied" exits 0 compresspdf in.pdf -t 5MB -o fits.pdf
check "as it is" cmp in.pdf fits.pdf

pages() { pdfinfo "$1" | awk '$1 == "Pages:" { print $2 }'; }
check "a cap that a lower resolution of the images meets" exits 0 compresspdf in.pdf -t 60k -o small.pdf
check "is kept" test "$(size small.pdf)" -le 60000
check "and not by much less" test "$(size small.pdf)" -ge 50000
check "the text is still text there" text small.pdf "selectable words"
check "both pages are there" test "$(pages small.pdf)" = 2

# page FILE PAGE-ENTRIES CATALOG-ENTRIES [OBJECT]...: a PDF of a page; the objects are 5 and on, and 4
# is a black square
page() {
  local file=$1 n=5 object
  {
    printf '%%PDF-1.7\n1 0 obj<</Type/Catalog/Pages 2 0 R%s>>endobj\n' "$3"
    printf '2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n'
    printf '3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 400]/Resources<<>>%s>>endobj\n' "$2"
    printf '4 0 obj<</Subtype/Form/BBox[0 0 9 9]/Length 12>>stream\n0 0 9 9 re f\nendstream endobj\n'
    for object in "${@:4}"; do printf '%d 0 obj%sendobj\n' "$((n++))" "$object"; done
    printf 'trailer<</Size %d/Root 1 0 R>>\n' "$n"
  } > "$file"
}
# Lines enough that only images of the page are smaller.
lines=$(awk 'BEGIN { srand(1); for (i = 0; i < 9000; i++) printf "%d %d m %d %d l S ", rand() * 400, rand() * 400, rand() * 400, rand() * 400 }')
note='<</Type/Annot/Subtype/Square/Rect[0 0 100 100]/AP<</N 4 0 R>>>>'
drawing="<</Length ${#lines}>>stream
$lines
endstream "
page dense.pdf '/Contents 5 0 R' '' "$drawing"
page cropped.pdf '/CropBox[0 0 100 100]/Contents 5 0 R/Annots[6 0 R]' '' "$drawing" "$note"

check "a cap that needs the page as an image" exits 0 compresspdf dense.pdf -t 60k -d 2400 -o image.pdf
check "says so" says rasterized
check "is kept" test "$(size image.pdf)" -le 60000
check "and not by much less" test "$(size image.pdf)" -ge 54000
check "a page has no more than the DPI asked for" exits 0 compresspdf dense.pdf -t 60k -d 41 -o image.pdf
check "or that one" says "@ 41 dpi"

check "a cap nothing reaches is a failure" exits 1 compresspdf in.pdf -t 100 -o never.pdf
check "which says so" says "target unreachable"
gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite -sOutputFile=words.pdf -c \
  '/Helvetica findfont 24 scalefont setfont 72 700 moveto (selectable words) show showpage'
exits 1 compresspdf words.pdf -t 100 -o never.pdf
check "what is written is no larger than the input" test "$(size never.pdf)" -le "$(size words.pdf)"

# The lowest resolution, at the quality asked for: a cap of exactly that size, then of a little more.
exits 1 compresspdf dense.pdf -t 100 -o floor.pdf
exits 0 compresspdf dense.pdf -t "$(size floor.pdf)" -o low.pdf
check "past the lowest resolution, a lower quality" says "@ 40 dpi, q40"
exits 1 compresspdf dense.pdf -t 100 -q 20 -o floor.pdf
for cap in "$(size floor.pdf)" $(($(size floor.pdf) * 51 / 50)); do
  check "a low quality that fits $cap is not called unreachable" exits 0 compresspdf dense.pdf -t "$cap" -q 20 -o low.pdf
done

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
: > empty.pdf
echo 'about %PDF-1.4' > about.pdf
exits 1 compresspdf locked.pdf
check "a password is named" says "protected by a password"
check "a locked one that fits is copied" exits 0 compresspdf locked.pdf -t 5MB -o copied.pdf
for bad in no empty about; do
  check "$bad.pdf, with a cap that it fits" exits 1 compresspdf "$bad.pdf" -t 5MB
done
head -c 1000000 in.pdf > cut.pdf
check "a damaged one gives what is left" exits 0 compresspdf cut.pdf
check "and says that some is not" says damaged
cat > lost.pdf << 'PDF'
%PDF-1.4
1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
2 0 obj<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2>>endobj
3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 99 99]>>endobj
trailer<</Root 1 0 R>>
PDF
exits 0 compresspdf lost.pdf -g
check "and how many pages are" says "1 of its 2 pages"
exits 0 compresspdf in.pdf
# shellcheck disable=SC2016  # $1 is the inner shell's
check "a sound one says no such thing" sh -c '! grep -q damaged "$1"' sh "$WORK/.log"
qpdf --encrypt --owner-password=a --bits=256 -- in.pdf owned.pdf
exits 0 compresspdf owned.pdf
# shellcheck disable=SC2016  # the same
check "nor does one that a password only keeps from changes" sh -c '! grep -q damaged "$1"' sh "$WORK/.log"

# Smaller already than what Ghostscript makes of it.
cat > tiny.pdf << 'PDF'
%PDF-1.4
1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 99 99]>>endobj
trailer<</Root 1 0 R>>
PDF
check "one that Ghostscript would only make larger" exits 0 compresspdf tiny.pdf
check "is no larger" test "$(size tiny-compressed.pdf)" -le "$(size tiny.pdf)"

ln -s in.pdf link.pdf
check "a link to a PDF is compressed" exits 0 compresspdf link.pdf
check "as the PDF is" test "$(size link-compressed.pdf)" -lt "$(size in.pdf)"
check "with a cap" exits 0 compresspdf link.pdf -t 60k -o link-small.pdf
check "which is kept" test "$(size link-small.pdf)" -le 60000

# What a viewer shows. An annotation or a form field without the Print flag is on the screen too.
# shellcheck disable=SC2329  # check calls it
black() { gs -q -dNOPAUSE -dBATCH -dPrinted=false -sDEVICE=inkcov -sOutputFile=- "$1" | awk '{ exit !($4 > 0.01) }'; }
page note.pdf '/Annots[5 0 R]' '' "$note"
page field.pdf '/Annots[5 0 R]' '/AcroForm<</Fields[5 0 R]>>' \
  '<</Type/Annot/Subtype/Widget/FT/Tx/T(a)/Rect[50 50 250 250]/AP<</N 4 0 R>>>>'
for name in note field; do
  check "a $name is on the page" black "$name.pdf"
  exits 0 compresspdf "$name.pdf" -g -o "$name-gray.pdf"
  check "and is kept" black "$name-gray.pdf"
done
check "a cropped page as an image" exits 0 compresspdf cropped.pdf -t 10k -o crop.pdf
check "is one" says rasterized
# to a pixel
# shellcheck disable=SC2016  # awk's
check "keeps its size" sh -c 'pdfinfo crop.pdf | awk "/^Page size:/ { exit !(\$3 > 99 && \$3 < 101 && \$5 > 99 && \$5 < 101) }"'
page sparse.pdf '/Contents 5 0 R/Annots[6 0 R]' '' "$drawing" "${note/0 0 100 100/0 0 400 400}"
exits 0 compresspdf sparse.pdf -t 9k -o noted.pdf
# shellcheck disable=SC2016  # the inner shell's
check "a page as an image keeps its note" sh -c '[ "$(gs -q -dNOPAUSE -dBATCH -sDEVICE=inkcov -sOutputFile=- noted.pdf | awk "{ print (\$4 > 0.99) }")" = 1 ]'
cat > sideways.ps << 'PS'
%!PS
/Helvetica findfont 14 scalefont setfont
100 100 moveto 90 rotate 9 { (sideways words) show } repeat showpage
PS
gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite -dAutoRotatePages=/None -sOutputFile=sideways.pdf sideways.ps
exits 0 compresspdf sideways.pdf -g
check "a page is not turned" sh -c 'pdfinfo sideways-compressed.pdf | grep -Eq "Page rot: +0"'

# The output.
echo precious > kept.pdf
check "an output that cannot be written whole" sh -c '! (ulimit -f 100; exec compresspdf in.pdf -t 5MB -o kept.pdf) 2> /dev/null'
check "leaves the one that was there" test "$(cat kept.pdf)" = precious
check "and nothing beside it" test -z "$(find . -name '.compresspdf.*')"
mkfifo pipe
check "an output that is no file" exits 2 timeout 20 compresspdf in.pdf -t 5MB -o pipe
check "is not replaced" test -p pipe
check "an output in no directory" exits 2 compresspdf in.pdf -o none/out.pdf
check "an output that ends with a slash" exits 2 compresspdf in.pdf -o none/
cp in.pdf mode.pdf
umask 022
for modes in '444 644' '400 600' '640 640' '666 644'; do
  chmod "${modes% *}" mode.pdf
  rm -f mode-compressed.pdf
  exits 0 compresspdf mode.pdf -t 5MB
  check "of a file of mode ${modes% *}, one of ${modes#* }" test "$(stat -c %a mode-compressed.pdf)" = "${modes#* }"
done
mkdir v.2
cp in.pdf v.2/scan
exits 0 compresspdf v.2/scan
check "the output of a file with no extension is beside it" test -s v.2/scan-compressed.pdf
echo old > private.pdf
chmod 600 private.pdf
exits 0 compresspdf in.pdf -o private.pdf
check "one that replaces a file, that file's" test "$(stat -c %a private.pdf)" = 600
ln -s led.pdf leads.pdf
exits 0 compresspdf in.pdf -o leads.pdf
check "an output that is a link is written where it leads" test -L leads.pdf -a -s led.pdf

check "an option there is not" exits 2 compresspdf in.pdf --fast
check "two inputs" exits 2 compresspdf in.pdf small.pdf
check "a value left out" exits 2 compresspdf in.pdf -o
check "an empty output name" exits 2 compresspdf in.pdf -o ''
check "an empty output name, with =" exits 2 compresspdf in.pdf --output=
check "an option for a value" exits 2 compresspdf in.pdf -t 5MB -o -g
check "a name like an option, with =" exits 0 compresspdf in.pdf -t 5MB --output=-g
check "is taken" test -s ./-g
check "a DPI past 64 bits" exits 2 compresspdf in.pdf -t 45k -d 18446744073709551716
check "a quality past 64 bits" exits 2 compresspdf in.pdf -t 45k -q 18446744073709551666
check "a size past 64 bits" exits 2 compresspdf in.pdf -t 99999999999G
check "a size of less than a byte" exits 2 compresspdf in.pdf -t 0.5
input_size=$(size in.pdf)
for cap in "$input_size" "${input_size}b" 2300k 2.3m 2.3MB 2.2Mib 2.2MIB 1g; do
  exits 0 compresspdf in.pdf -t "$cap" -o fits.pdf
  check "$cap is a size it fits" says "already under target"
done
for cap in "$((input_size - 1))" 2.2m 2.1mi; do
  exits 0 compresspdf in.pdf -t "$cap" -o fits.pdf
  check "$cap is one it does not" says "vector-preserving"
done
check "a DPI and a quality with zeros ahead" exits 0 compresspdf dense.pdf -t 60k -d 0090 -q 080 -o zeros.pdf
check "are those numbers" says "@ 90 dpi, q80"
mkdir 'a%d b'
check "a % in TMPDIR" exits 0 env TMPDIR="$PWD/a%d b" compresspdf dense.pdf -t 60k -d 41 -o percent.pdf

# With no loss, if that is enough: its form field is still one.
page form.pdf '/Contents 6 0 R/Annots[5 0 R]' '/AcroForm<</Fields[5 0 R]>>' \
  '<</Type/Annot/Subtype/Widget/FT/Tx/T(a)/Rect[50 50 250 250]/AP<</N 4 0 R>>>>' "$drawing"
qpdf --stream-data=uncompress form.pdf loose.pdf 2> /dev/null || true
check "a cap that packing meets" exits 0 compresspdf loose.pdf -t "$(($(size loose.pdf) - 1))" -o packed.pdf
check "loses nothing" says lossless
check "not a form field" sh -c 'qpdf --qdf packed.pdf - 2> /dev/null | grep -aq /AcroForm'

# A PNG's stream is smaller for its predictor, which packing must not drop.
gs -q -dNOPAUSE -dBATCH -sDEVICE=pnggray -g900x900 -r72 -sOutputFile=smooth.png -c \
  '/s 900 string def /y 0 def 900 dup scale 900 900 8 [900 0 0 900 0 0]
   { 0 1 899 { dup dup mul y dup mul add 1500 idiv 255 and s 3 1 roll put } for /y y 1 add def s } image showpage'
img2pdf smooth.png -o smooth.pdf
check "a predictor is kept" exits 0 compresspdf smooth.pdf -o smooth-small.pdf
check "and what it saves" test "$(size smooth-small.pdf)" -le "$(size smooth.pdf)"
check "in packing too" exits 0 compresspdf smooth.pdf -t "$(($(size smooth.pdf) - 1))" -o smooth-small.pdf
check "which is enough" says lossless

# A scan of 200 DPI, between what is lowered to 150 and what is asked for.
gs -q -dNOPAUSE -dBATCH -sDEVICE=jpeg -dJPEGQ=95 -r200 -sOutputFile=scan.jpg dense.pdf 2> /dev/null
img2pdf scan.jpg -o jpeg.pdf
exits 0 compresspdf jpeg.pdf -o jpeg-any.pdf
exits 0 compresspdf jpeg.pdf -t "$(($(size jpeg-any.pdf) * 9 / 10))" -o jpeg-small.pdf
# shellcheck disable=SC2016  # awk's
check "a resolution above 150 is tried" sh -c 'pdfimages -list jpeg-small.pdf | awk "END { exit !(\$13 > 155) }"'

# Gray, whatever the way.
gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite -sOutputFile=red.pdf -c '1 0 0 setrgbcolor 0 0 300 300 rectfill
  0 0 1 setrgbcolor 1 1 4000 { pop rand 600 mod rand 700 mod moveto rand 600 mod rand 700 mod lineto stroke } for showpage'
# shellcheck disable=SC2329  # check calls it
gray() { gs -q -dNOPAUSE -dBATCH -sDEVICE=inkcov -sOutputFile=- "$1" | awk '{ exit $1 + $2 + $3 > 0 }'; }
check "a PDF in colour" exits 1 gray red.pdf
check "in gray" exits 0 compresspdf red.pdf -g -o gray.pdf
check "it has none" gray gray.pdf
check "in gray, though it fits" exits 0 compresspdf red.pdf -g -t 5MB -o gray.pdf
check "it has none either" gray gray.pdf
check "in gray, as an image" exits 0 compresspdf red.pdf -g -t 20k -o gray.pdf
check "is one of those" says rasterized
check "nor has it" gray gray.pdf

# A black-and-white scan.
gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite -dMonoImageResolution=600 -sOutputFile=scan.pdf -c \
  '/s 150 string def gsave 288 dup scale 1200 1200 true [1200 0 0 1200 0 0]
   { 0 1 149 { s exch rand 4 mod 0 eq { rand 256 mod } { 0 } ifelse put } for s } imagemask grestore showpage'
check "a 1-bit image is lowered too" exits 0 compresspdf scan.pdf -t "$(($(size scan.pdf) / 4))" -o lowered.pdf
check "and is still one" sh -c 'pdfimages -list lowered.pdf | tail -n 1 | grep -Eq " (stencil|image) .* 1 +1 "'

# The script itself, with stubs ahead of its programs.
calls() { wc -l < "$WORK/calls"; }
gs=$(command -v gs)
stub gs << STUB
echo "\$TMPDIR" >> "$WORK/calls"
exec "$gs" "\$@"
STUB
# Its size does not grow as the square of the resolution: lines, and a small image.
gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite -dEncodeGrayImages=false -sOutputFile=uneven.pdf -c \
  '1 1 6000 { pop rand 600 mod rand 700 mod moveto rand 600 mod rand 700 mod lineto stroke } for
   /s 200 string def 72 72 scale 200 200 8 [200 0 0 200 0 0]
   { 0 1 199 { s exch rand 256 mod put } for s } image showpage'
exits 0 env PATH="$WORK/stubs:$PATH" bash "$script" uneven.pdf -t 54000 -o few.pdf
# shellcheck disable=SC2016  # the inner shell's
check "Ghostscript's temporary files are in the workspace" sh -c '! grep -qx "$TMPDIR" "$1"' sh "$WORK/calls"
check "few tries, $(calls), find the resolution" test "$(calls)" -le 16
for status in 1 2; do
  stub img2pdf << STUB
echo boom
exit $status
STUB
  check "a program that fails, with $status, ends the run" exits 1 env PATH="$WORK/stubs:$PATH" bash "$script" dense.pdf -t 60k -o boom.pdf
  check "with what it said" says boom
  check "and no output" test ! -e boom.pdf
done
rm "$WORK/stubs/img2pdf"
stub gs << STUB
touch "$WORK/started"
"$gs" "\$@"
sleep 0.5
STUB
for signal in HUP INT TERM; do
  rm -f "$WORK/started"
  # A shell without job control starts a command in the background deaf to SIGINT.
  PATH="$WORK/stubs:$PATH" setsid env --default-signal bash "$script" in.pdf -o cancelled.pdf > /dev/null 2>&1 &
  while [ ! -e "$WORK/started" ]; do sleep 0.05; done
  kill -s "$signal" $!
  status=0
  wait $! 2> /dev/null || status=$?
  check "SIG$signal ends it" test "$status" = $((128 + $(kill -l "$signal")))
  check "with no output" test ! -e cancelled.pdf
done

check "the input is unchanged" test "$(sha256sum < in.pdf)" = "$before"
check "no workspace is left" test -z "$(ls -A tmp)"

for name in @x.pdf %x.pdf -x.pdf ' x.pdf'; do
  cp tiny.pdf "./$name"
  check "a file named '$name'" exits 0 compresspdf -- "$name"
  check "gives its PDF" test -s "./${name%.pdf}-compressed.pdf"
done

cp tiny.pdf ./-
check "a file named - is not the standard input" exits 0 sh -c 'echo no | compresspdf -t 5MB -o dash.pdf -- -'
check "but itself" cmp tiny.pdf dash.pdf
check "nor one to write" exits 0 compresspdf tiny.pdf -t 5MB --output=-
check "which says its size" says "$(size tiny.pdf)B)  [already"

mkdir tmp/compresspdf.{ghijkl,abcdef,notours}
touch tmp/compresspdf.{ghijkl,abcdef}/.compresspdf
exec 8< tmp/compresspdf.abcdef
flock 8
exits 0 compresspdf in.pdf -o reaped.pdf
check "a workspace whose run died is removed" test ! -e tmp/compresspdf.ghijkl
check "one in use is not" test -d tmp/compresspdf.abcdef
check "nor a directory of the user's" test -d tmp/compresspdf.notours

finish
