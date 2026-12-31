#!/usr/bin/env bash
# sax, as installed, on presentations made here: the parts of a .pptx and an .odp that say what is on
# which slide, and the records of a .ppt that lead to its sounds. The script itself where a program has
# a stub. Needs ffmpeg, zip and gsf.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/sax.sh
cd "$WORK"
export HOME=$WORK
mkdir tmp decks
export TMPDIR=$WORK/tmp

ff() { ffmpeg -nostdin -v error "$@"; }
tone() { ff -f lavfi -i "sine=frequency=440:duration=$1" "${@:2}"; }
seconds() { ffprobe -v error -show_entries format=duration -of csv=p=0 "$1" | cut -d. -f1; }
# lengths DIR: of its tracks, in order
lengths() { for f in "$1"/*; do seconds "$f"; done | xargs; }

rel=http://schemas.openxmlformats.org/officeDocument/2006/relationships
# rels ID TYPE ATTRIBUTES...: a part of relationships
rels() {
  echo '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
  while (($# > 0)); do
    echo "<Relationship Id='$1' Type='$rel/$2' $3/>"
    shift 3
  done
  echo '</Relationships>'
}

# pptx FILE MEDIA...: one slide for each, which is a file, or the target of a link if there is none.
# The slides' own names are in the opposite order.
pptx() {
  local out=$PWD/$1 n=$(($# - 1)) media slides=() ids=""
  rm -rf deck && mkdir -p deck/_rels deck/ppt/{_rels,media,slides/_rels}
  shift
  rels rId1 officeDocument "Target='ppt/presentation.xml'" > deck/_rels/.rels
  for media in "$@"; do
    slides+=("s$n" slide "Target='slides/slide$n.xml'")
    ids+="<p:sldId id='$((255 + n))' r:id='s$n'/>"
    echo "<p:sld xmlns:p='urn:p' xmlns:r='$rel'><p:audioFile r:link='rId1'/><p:media r:embed='rId2'/></p:sld>" > "deck/ppt/slides/slide$n.xml"
    if [[ -f $media ]]; then
      cp "$media" deck/ppt/media
      media="Target='../media/${media##*/}'"
    else
      media="Target='$media' TargetMode='External'"
    fi
    # as PowerPoint does: twice, under two types
    rels rId1 audio "$media" rId2 media "$media" > "deck/ppt/slides/_rels/slide$n.xml.rels"
    n=$((n - 1))
  done
  echo "<p:presentation xmlns:p='urn:p' xmlns:r='$rel'><p:sldIdLst>$ids</p:sldIdLst></p:presentation>" > deck/ppt/presentation.xml
  rels "${slides[@]}" > deck/ppt/_rels/presentation.xml.rels
  pack "$out"
}
pack() { (cd deck && rm -f "$1" && zip -qr "$1" .); }

tone 1 zebra.wav
tone 2 apple.m4a
tone 3 mango.mp3
ff -f lavfi -i color=size=16x16:duration=1 muted.mp4
pptx "decks/A talk.pptx" zebra.wav apple.m4a mango.mp3
pptx decks/silent.pptx muted.mp4

check "each track is extracted" exits 0 sax -i "decks/A talk.pptx" -a WAV -o out
check "in the slides' order, not their files'" test "$(lengths "out/A talk_audios")" = "1 2 3"
check "in the format asked for" test "$(find out -name '*.wav' | wc -l)" = 3
check "a second run takes another name" exits 0 sax -i "decks/A talk.pptx" -a wav -o out
check "and keeps the first" test -d "out/A talk_audios" -a -d "out/A talk_audios_1"

check "a directory, joined" exits 0 sax --input=decks -c --audio-format=flac --output-dir=joined
check "into one file" test "$(seconds "joined/A talk.flac")" = 6
check "nothing from a muted video" test "$(find joined -type f | wc -l)" = 1

# What a slide refers to, and how.
pptx once.pptx zebra.wav apple.m4a zebra.wav
exits 0 sax -i once.pptx -o once
check "media on two slides is taken once, at the first" test "$(lengths once/once_audios)" = "1 2"
pptx odd.pptx zebra.wav apple.m4a
mv deck/ppt/media/zebra.wav "deck/ppt/media/ze bra.bin"
sed -i 's|\.\./media/zebra.wav|/PPT/media/ze%20bra.bin|' deck/ppt/slides/_rels/*
sed -i 's|http://schemas.openxmlformats.org/officeDocument/2006|http://purl.oclc.org/ooxml/officeDocument|g; s|openxmlformats.org/package/2006|example.org|' \
  deck/ppt/*.xml deck/ppt/slides/*.xml deck/_rels/.rels deck/ppt/_rels/* deck/ppt/slides/_rels/*
pack "$PWD/odd.pptx"
check "an absolute reference, encoded, in another case and namespace, of no known extension" exits 0 sax -i odd.pptx -o odd
check "is followed" test "$(lengths odd/odd_audios)" = "1 2"
pptx linked.pptx zebra.wav https://example.org/film.mp4
check "a link" exits 0 sax -i linked.pptx -o linked
check "is named" says "links to https://example.org/film.mp4"
pptx gone.pptx zebra.wav apple.m4a
rm deck/ppt/media/apple.m4a
pack "$PWD/gone.pptx"
check "media that is not there" exits 0 sax -i gone.pptx -o gone
check "is named" says "refers to '../media/apple.m4a'"
check "and counted" says "of 1 presentation(s) some audio"
pptx noslides.pptx zebra.wav apple.m4a
rm -r deck/_rels
pack "$PWD/noslides.pptx"
check "without its list of slides" exits 0 sax -i noslides.pptx -o noslides
check "media is taken by name" test "$(lengths noslides/noslides_audios)" = "2 1"
check "which is said" says "its slides cannot be read"

check "of a link that a slide has twice, once" test "$(grep -c 'links to' <(sax -i linked.pptx -o linked 2>&1))" = 1
pptx null.pptx zebra.wav NULL
exits 0 sax -i null.pptx -o null
check "NULL is no link" sh -c '! grep -q "links to" .log'
pptx badslide.pptx zebra.wav apple.m4a
echo '<p:sld' > deck/ppt/slides/slide2.xml
pack "$PWD/badslide.pptx"
check "a slide that is no XML" exits 0 sax -i badslide.pptx -o badslide
check "is counted" says "one of its slides cannot be read"
pptx badmain.pptx zebra.wav apple.m4a
echo '<p:presentation' > deck/ppt/presentation.xml
pack "$PWD/badmain.pptx"
exits 0 sax -i badmain.pptx -o badmain
check "a list of slides that is no XML is said" says "its slides cannot be read"
pptx lostslide.pptx zebra.wav apple.m4a
rm deck/ppt/slides/slide1.xml
pack "$PWD/lostslide.pptx"
exits 0 sax -i lostslide.pptx -o lostslide
check "a slide that is not there is said" says "one of its slides cannot be read"
# A presentation costs only itself.
mkdir batch
pptx batch/1.pptx
check "one with no slides" exits 0 sax -i batch/1.pptx
pptx batch/2.pptx zebra.wav
sed -i "s/ Id='[^']*'//" deck/ppt/_rels/* deck/ppt/slides/_rels/*
pack "$PWD/batch/2.pptx"
pptx batch/3.pptx zebra.wav
rm deck/ppt/media/*
pack "$PWD/batch/3.pptx"
pptx batch/4.pptx zebra.wav
check "one that fails" exits 1 sax -i batch -o batch-out
check "costs only itself" test -d batch-out/4_audios
check "and is counted, as one whose only media is not there" says "1 failure"
for what in Id= r:link=; do
  pptx noid.pptx zebra.wav apple.m4a
  sed -i "s/ $what'[^']*'//" deck/ppt/slides/_rels/slide1.xml.rels
  [ "$what" = Id= ] || rm deck/ppt/slides/_rels/slide1.xml.rels
  pack "$PWD/noid.pptx"
  check "a slide's media with no $what" exits 0 sax -i noid.pptx -o noid
  check "is counted, $what" says "some audio may be missing"
done
pptx root.pptx zebra.wav apple.m4a
mv deck/ppt/presentation.xml deck && mv deck/ppt/_rels/* deck/_rels
sed -i 's|slides/|ppt/slides/|' deck/_rels/presentation.xml.rels
sed -i 's|ppt/presentation|presentation|' deck/_rels/.rels
pack "$PWD/root.pptx"
exits 0 sax -i root.pptx -o root
check "a list of slides at the top of the archive" test "$(lengths root/root_audios)" = "1 2"

# ODF: the sound of a transition is in the page's style, ahead of all pages.
urn=urn:oasis:names:tc:opendocument:xmlns
rm -rf deck && mkdir -p deck/Media && cp apple.m4a mango.mp3 deck/Media && cp zebra.wav "deck/Media/ze bra.wav" && cp zebra.wav "deck/Media/a%20b.wav"
cp zebra.wav deck/Media/Case.wav && cp apple.m4a deck/Media/case.wav && cp zebra.wav "deck/Media/1: c.wav" && cp apple.m4a deck/Media/50%.wav
page() { echo "<draw:page draw:style-name='$1'><draw:frame><draw:plugin xlink:href='$2'/></draw:frame></draw:page>"; }
cat > deck/content.xml << END
<office:document-content xmlns:office='$urn:office:1.0' xmlns:draw='$urn:drawing:1.0' xmlns:style='$urn:style:1.0'
  xmlns:presentation='$urn:presentation:1.0' xmlns:xlink='http://www.w3.org/1999/xlink'>
<style:style style:name='two'><style:drawing-page-properties><presentation:sound xlink:href='Media/apple.m4a'/></style:drawing-page-properties></style:style>
<office:body>$(page one vnd.sun.star.Package:Media/mango.mp3)$(page two 'Media/ze bra.wav')$(page one ./Media/ze%20bra.wav)$(page one ../media/CASE.wav)
$(page one Media/Case.wav)$(page one Media/case.wav)$(page one 'Media/1: c.wav')$(page one Media/50%.wav)
<draw:page><office:event-listeners><presentation:sound xlink:href='Media/click.wav'/></office:event-listeners>
<anim:par xmlns:anim='$urn:animation:1.0'><anim:audio xlink:href='Media/zz.mp3'/></anim:par></draw:page></office:body>
</office:document-content>
END
cp apple.m4a deck/Media/click.wav && cp mango.mp3 deck/Media/zz.mp3
pack "$PWD/pages.odp"
check "an .odp" exits 0 sax -i pages.odp -o odp
check "is taken page by page" test "$(lengths odp/pages_audios)" = "3 2 1 1 2 1 2 2 3 1"
check "and its link is named" says "links to ../media/CASE.wav"
check "alone" test "$(grep -c 'warning' .log)" = 1
mkdir deck/META-INF && echo '<manifest:encryption-data/>' > deck/META-INF/manifest.xml
pack "$PWD/locked.odp"
check "one with a password" exits 1 sax -i locked.odp -o odp
check "is said to have it" says password

# The .ppt of [MS-PPT]: records of a type, a length and a body; the numbers are little-endian.
number() { printf '%b' "$(printf '\\x%02x' $(($1 & 255)) $(($1 >> 8 & 255)) $(($1 >> 16 & 255)) $(($1 >> 24 & 255)))"; }
# record VERSION TYPE COMMAND...: with what the command prints as its body
record() {
  local body
  body=$(mktemp)
  "${@:3}" > "$body"
  number $(($1 | $2 << 16))
  number "$(size "$body")"
  cat "$body"
  rm "$body"
}
size() { stat -c %s "$1"; }
# shellcheck disable=SC2329  # record calls them
{
  numbers() { for n in "$@"; do number "$n"; done; }
  sound() { record 0 2023 cat "$1"; }
  sounds() { record 0 2021 number 1 && for f in "$@"; do record 15 2022 sound "$f"; done; }
  empty() { record 0 2021 number 1 && record 15 2022 record 0 4026 true; }
  document() { record 15 1033 record 15 4112 true && record 95 2020 sounds "$@"; }
}
# ppt FILE TOKEN LOOP: the document as it is now, then as it was, and two edits, the second of which
# has a new place for the first alone. LOOP: the last edit is before itself.
ppt() {
  local old dir edit new entry=$((1 << 20 | 1)) before
  mkdir -p ole && rm -f ole/*
  (
    cd ole
    doc="PowerPoint Document"
    record 15 1000 document ../zebra.wav ../apple.aiff ../big.wav > "$doc"
    old=$(size "$doc")
    record 15 1000 document ../apple.aiff >> "$doc"
    dir=$(size "$doc")
    record 0 6002 numbers "$entry" "$old" >> "$doc"
    edit=$(size "$doc")
    record 0 4085 numbers 0 0 0 "$dir" 1 0 0 >> "$doc"
    before=$edit
    dir=$(size "$doc")
    if [[ $3 ]]; then
      entry=$((entry + 6))
      before=$((dir + 16))
    fi
    record 0 6002 numbers "$entry" 0 >> "$doc"
    new=$(size "$doc")
    record 0 4085 numbers 0 0 "$before" "$dir" 1 0 0 >> "$doc"
    record 0 4086 numbers 20 "$2" "$new" > "Current User"
    gsf createole "../$1" "$doc" "Current User" > /dev/null 2>&1
  )
}
tone 2 apple.aiff
tone 9 big.wav
ppt old.ppt 0xE391C05F ""
check "the sounds of a .ppt" exits 0 sax -i old.ppt -a wav -o ppt
check "are those of its last edit" test "$(lengths ppt/old_audios)" = "1 2 9"
check "the last one whole" cmp <(ff -i ppt/old_audios/0003.wav -f s16le -) <(ff -i big.wav -f s16le -)
check "and a link is said" says "links to 1 sound"
# One document alone: COMMAND... prints it.
one_ppt() {
  rm -f ole/*
  (
    cd ole
    "${@:2}" > "PowerPoint Document"
    at=$(size "PowerPoint Document")
    record 0 6002 numbers $((1 << 20 | 1)) 0 >> "PowerPoint Document"
    record 0 4085 numbers 0 0 0 "$at" 1 0 0 >> "PowerPoint Document"
    record 0 4086 numbers 20 0xE391C05F $((at + 16)) > "Current User"
    gsf createole "../$1" "PowerPoint Document" "Current User" > /dev/null 2>&1
  )
}
one_ppt nodata.ppt record 15 1000 record 95 2020 empty
check "a sound with no data" exits 1 sax -i nodata.ppt -o ppt
check "is said to have none" says "one of its sounds has no data"
# The list of sounds says that it is longer than the document.
one_ppt overrun.ppt record 15 1000 cat <(number $((95 | 2020 << 16)) && number 5000 && record 15 2022 true)
check "a list of sounds longer than its document" exits 1 sax -i overrun.ppt -o ppt
# shellcheck disable=SC2329  # one_ppt calls it
cut_short() {
  tone 1 -y first.wav
  number $((15 | 1000 << 16)) && number 900000 && number $((95 | 2020 << 16)) && number 800000
  record 15 2022 record 0 2023 cat first.wav
  number $((15 | 2022 << 16)) && number 700000 && number $((2023 << 16)) && number 600000 && head -c 40000 first.wav
}
one_ppt cut.ppt cut_short
check "a .ppt cut in its second sound" exits 0 sax -i cut.ppt -o cut
check "is said to be" says "it is cut short"
check "and its list too" says "its list of sounds is damaged"
check "and gives the first" test "$(seconds cut/cut_audios/0001.mp3)" = 1
one_ppt zeros.ppt record 15 1000 head -c 1000000 /dev/zero
check "125000 empty records are not all read" exits 1 timeout 60 sax -i zeros.ppt -o ppt
if [[ -n ${POWERPOINT_FILE-} ]]; then # nix/suites.nix has it
  check "a .ppt that PowerPoint made" exits 0 sax -i "$POWERPOINT_FILE" -a wav -o powerpoint
  check "gives its sound whole" test "$(ff -i powerpoint/*/0001.wav -f md5 -)" = MD5=d510576790e18727c3c53a3394011aaa
else
  echo "SKIP a .ppt that PowerPoint made: no POWERPOINT_FILE"
fi
ppt loop.ppt 0xE391C05F loop
check "a circle of edits ends" exits 1 timeout 20 sax -i loop.ppt -o ppt
ppt secret.ppt 0xF3D1C4DF ""
check "a .ppt with a password" exits 1 sax -i secret.ppt -o ppt
check "is said to have it" says password
echo x > EncryptedPackage && gsf createole secret.pptx EncryptedPackage > /dev/null 2>&1
check "a .pptx with one" exits 1 sax -i secret.pptx -o ppt
check "is too" says password
echo x > Workbook && gsf createole sheet.ppt Workbook > /dev/null 2>&1
check "what has no document" exits 1 sax -i sheet.ppt -o ppt
cp "decks/A talk.pptx" wrong.ppt
check "a .pptx named .ppt" exits 0 sax -i wrong.ppt -o ppt
check "is read as what it is" test "$(lengths ppt/wrong_audios)" = "1 2 3"

# Damage.
echo no > none.mp3
pptx decks/partly.pptx zebra.wav apple.m4a none.mp3 mango.mp3
check "one bad track costs only itself" exits 0 sax -i decks/partly.pptx -o part
check "and is named" says none.mp3
check "the others are there" test "$(find part -name '*.mp3' | wc -l)" = 3
pptx onlybad.pptx none.mp3
check "a presentation whose only track is bad fails" exits 1 sax -i onlybad.pptx -o onlybad
ff -f lavfi -i sine=duration=0.00001 -t 0 empty.wav || true
pptx onlyempty.pptx empty.wav
check "as one of a track with no sound in it" exits 1 sax -i onlyempty.pptx -o onlybad
check "and nothing is written for them" test -z "$(ls -A onlybad)"
pptx gaps.pptx zebra.wav muted.mp4 mango.mp3
exits 0 sax -i gaps.pptx -o gaps
check "tracks have no gap in their numbers" test -s gaps/gaps_audios/0002.mp3 -a ! -e gaps/gaps_audios/0003.mp3
ff -f lavfi -i sine -f lavfi -i sine -t 1 -map 0 -map 1 two.mka
pptx two.pptx two.mka
exits 0 sax -i two.pptx -o two
check "of two streams in a file, one is said to be left" says "'two.mka' has 2 audio streams"
tone 4 hole.m4a
head -c 12000 /dev/zero | dd of=hole.m4a bs=1 seek=8000 conv=notrunc status=none
pptx hole.pptx hole.m4a
check "a track with a hole" exits 0 sax -i hole.pptx -o hole
check "is said to have it" says "ffmpeg complains of 'hole.m4a'"
check "and counted" says "of 1 presentation(s) some audio"
exits 0 sax -i "decks/A talk.pptx" -o sound
# shellcheck disable=SC2016  # the inner shell's
check "a sound one is not" sh -c '! grep -q "warning" "$1"' sh .log
pptx torn.pptx zebra.wav apple.m4a
at=$(LC_ALL=C grep -abo ppt/media/apple.m4a torn.pptx | head -n 1 | cut -d: -f1)
printf XXXX | dd of=torn.pptx bs=1 seek=$((at - 30)) conv=notrunc status=none
check "a damaged archive gives what is left" exits 0 sax -i torn.pptx -o torn
check "and says that some is not" says "of 1 presentation(s) some audio"
{ echo junk && cat "decks/A talk.pptx"; } > prefixed.pptx
check "a zip with something ahead of it" exits 0 sax -i prefixed.pptx -o prefixed
check "is whole" test "$(lengths prefixed/prefixed_audios)" = "1 2 3"
mkdir twice
pptx twice/twice.pptx zebra.wav
cp zebra.wav deck/ppt/media/a1.wav && cp mango.mp3 deck/ppt/media/a2.wav && rm deck/ppt/media/zebra.wav
sed -i s/zebra/a1/ deck/ppt/slides/_rels/*
pack "$PWD/twice/twice.pptx"
sed -i s/a2.wav/a1.wav/g twice/twice.pptx
cp "decks/A talk.pptx" twice/zz.pptx
check "a member twice in the archive" exits 0 sax -i twice -o twice-out
check "is taken twice" test "$(find twice-out/twice_audios -type f | wc -l)" = 2
check "and costs no other presentation" test "$(find twice-out/zz_audios -type f | wc -l)" = 3
echo no > broken.pptx
check "a file that is no archive fails" exits 1 sax -i broken.pptx -o broken

# What a track is made of.
ff -ss 1.3 -i apple.m4a -c copy cut.m4a
ff -f lavfi -i sine=duration=1:sample_rate=48000 -c:a libopus rate.opus
pptx kinds.pptx cut.m4a rate.opus
check "a cut one, whose first piece is short" exits 0 sax -i kinds.pptx -a flac -o kinds
check "is not lost" test "$(find kinds -name '*.flac' | wc -l)" = 2
check "a track keeps its rate and channels" test "$(ffprobe -v error -show_entries stream=sample_rate,channels -of csv=p=0 kinds/kinds_audios/0002.flac)" = 48000,1
check "and joined, all have the same" exits 0 sax -c -i kinds.pptx -a wav -o kinds
check "in stereo" test "$(ffprobe -v error -show_entries stream=sample_rate,channels -of csv=p=0 kinds/kinds.wav)" = 44100,2
for kind in wmv mov aif; do tone 1 "new.$kind"; done
pptx types.pptx zebra.wav && cp new.* deck/ppt/media && pack "$PWD/types.pptx"
exits 0 sax -i types.pptx -o types
check "media that no slide has is taken too, of any type" test "$(find types -name '*.mp3' | wc -l)" = 4

# Names.
mkdir brackets
cp "decks/A talk.pptx" "brackets/Talk [12]*.pptx"
cp decks/silent.pptx "brackets/Talk 1.pptx"
check "brackets in a name" exits 0 sax -i "brackets/Talk [12]*.pptx" -o brackets/out
check "are no pattern" test "$(find brackets/out -name '*.mp3' | wc -l)" = 3
mkdir -p found/a:b && cp "decks/A talk.pptx" found/a:b/colon.pptx
ln -s ../decks/silent.pptx found/link.pptx
cp decks/silent.pptx found/MACRO.PPTM
echo x > "found/~\$open.pptx"
echo x > found/._mac.pptx
ln -s found links
check "a link to a directory, without the marks of PowerPoint and macOS" exits 0 sax -i links
check "with what is linked in it" says links/link.pptx
check "and what has macros" says links/MACRO.PPTM
check "beside each, with a colon in the path" test "$(lengths found/a:b/colon_audios)" = "1 2 3"
ln -s "decks/A talk.pptx" link.pptx
check "a link to a file" exits 0 sax -i link.pptx -o linkout
check "gives its audio" test "$(lengths linkout/link_audios)" = "1 2 3"
for dir in a:b -x; do check "an output directory named $dir" exits 0 sax -i link.pptx "--output-dir=$dir" && check "has the tracks" test -s "./$dir/link_audios/0003.mp3"; done
mkdir "it's *"
check "a quote and a * in TMPDIR, joined" exits 0 env TMPDIR="$WORK/it's *" sax -c -i link.pptx -o quote
mkdir -p ./-tmp
check "and a relative one" exits 0 env TMPDIR=-tmp sax -c -i link.pptx -o quote
mkdir same && for d in c b a; do mkdir same/$d && cp decks/silent.pptx same/$d/talk.pptx; done
exits 0 sax -i same
check "presentations are taken in order" test "$(grep -o 'same/./' .log | xargs)" = "same/a/ same/b/ same/c/"

mkdir mine
exits 0 sax -i "decks/A talk.pptx" -o mine
check "with the usual mode" test "$(stat -c %a "mine/A talk_audios")" = "$(stat -c %a mine)"
echo mine > "mine/A talk.mp3"
exits 0 sax -c -i "decks/A talk.pptx" -o mine
check "a file of the user's stays" test "$(cat "mine/A talk.mp3")" = mine
check "and the next name is taken" test -s "mine/A talk_1.mp3"
check "with the usual mode too" test "$(stat -c %a "mine/A talk_1.mp3")" = "$(stat -c %a "mine/A talk.mp3")"

mkdir full && chmod 500 full
if [ -w full ]; then
  echo "SKIP a directory that cannot be written: this user writes everywhere"
else
  check "a directory it cannot write in" exits 2 sax -c -i "decks/A talk.pptx" -o full
fi

mkdir -p hidden/closed && cp "decks/A talk.pptx" hidden && chmod 0 hidden/closed
if [ -r hidden/closed ]; then
  echo "SKIP a directory that cannot be read: this user reads everything"
else
  check "a directory it cannot read is a failure" exits 1 sax -i hidden -o hidden-out
  check "and the others are done" test -d "hidden-out/A talk_audios"
fi
chmod 700 hidden/closed

mkdir -p option/-delete && cp "decks/A talk.pptx" option/-delete && echo mine > option/important
(cd option && exits 0 sax --input=-delete -o ../option-out)
check "a directory named as an option of find" test -d "option-out/A talk_audios"
check "deletes nothing" test -f option/important

real=$(command -v ffmpeg)
# A Ctrl-C, which ffmpeg gets too, and ends as if by itself.
# shellcheck disable=SC2016  # the stub expands them
stub ffmpeg <<< 'echo x >> "$HOME/calls"; kill -INT "$PPID"; exit 255'
PATH="$WORK/stubs:$PATH" check "a Ctrl-C ends the run" exits 130 "$script" -i decks -o stopped
check "at once" test "$(wc -l < calls)" = 1
check "with nothing left behind" test -z "$(ls -A stopped)"
# shellcheck disable=SC2016
stub ffmpeg <<< 'case "$*" in *concat*) kill -INT "$PPID"; exit 255 ;; esac; exec '"$real"' "$@"'
PATH="$WORK/stubs:$PATH" check "also while it joins" exits 130 "$script" -c -i "decks/A talk.pptx" -o stopped
check "with nothing either" test -z "$(ls -A stopped)"

# Another run takes the name while this one is at work.
stub ffmpeg << STUB
mkdir -p "\$HOME/race/A talk_audios" && echo theirs > "\$HOME/race/A talk_audios/note"
echo theirs > "\$HOME/race/A talk.mp3"
exec $real "\$@"
STUB
mkdir race
PATH="$WORK/stubs:$PATH" check "a name taken meanwhile" exits 0 "$script" -i "decks/A talk.pptx" -o race
check "is left to the other" test "$(ls "race/A talk_audios")" = note
check "and the next is taken" test "$(find "race/A talk_audios_1" -name '*.mp3' | wc -l)" = 3
rm -r race && mkdir race
PATH="$WORK/stubs:$PATH" check "a file's name too" exits 0 "$script" -c -i "decks/A talk.pptx" -o race
check "is left to the other" test "$(cat "race/A talk.mp3")" = theirs
check "and the next is taken" test -s "race/A talk_1.mp3"

# shellcheck disable=SC2016
stub ffmpeg <<< 'case "$*" in *concat*) echo boom >&2; exit 1 ;; esac; exec '"$real"' "$@"'
PATH="$WORK/stubs:$PATH" check "tracks that cannot be joined" exits 1 "$script" -c -i "decks/A talk.pptx" -o unjoined
check "leave nothing" test -z "$(ls -A unjoined)"
for signal in HUP TERM; do
  stub ffmpeg <<< "kill -$signal \$PPID; sleep 0.2"
  PATH="$WORK/stubs:$PATH" check "SIG$signal ends the run" exits $((128 + $(kill -l $signal))) "$script" -i decks -o stopped
  check "and leaves nothing" test -z "$(ls -A stopped)"
done
rm stubs/ffmpeg
# And in the last moment, once it has been found free.
stub mv << STUB
for name; do :; done
[ "\$1" != -T ] || [ -e "\$HOME/late.done" ] || { touch "\$HOME/late.done" && echo theirs > "\$name"; }
exec $(command -v mv) "\$@"
STUB
mkdir late
PATH="$WORK/stubs:$PATH" check "a name that is taken as it is given" exits 0 "$script" -c -i "decks/A talk.pptx" -a flac -o late
check "stays the other's" test "$(cat "late/A talk.flac")" = theirs
check "and the track is beside it" test -s "late/A talk_1.flac"
stub mv <<< 'exit 1'
PATH="$WORK/stubs:$PATH" check "an output that cannot get its name" exits 1 "$script" -i decks -o unplaced
check "leaves nothing" test -z "$(ls -A unplaced)"
rm stubs/mv

for wrong in "" "-i none.pptx" "-i decks -a ogg -o never" "-i -c" "-i decks -o" "--input= -c" "--output-dir= -i decks" "decks" "-i decks --fast"; do
  # shellcheck disable=SC2086  # the words are the arguments
  check "a mistake in the options: '$wrong'" exits 2 sax $wrong
done
check "makes no directory" test ! -e never
check "no presentation" exits 1 sax -i mine
check "no workspace is left" test -z "$(ls -A tmp)"

finish
