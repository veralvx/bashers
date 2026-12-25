#!/usr/bin/env bash
# sax, as installed, on presentations made of a zip and its media, which is all it reads of a
# .pptx. The old binary formats, which LibreOffice converts first, are not covered. Needs ffmpeg,
# ffprobe and zip.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# The script itself, for stubs of what it calls.
script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/sax.sh
cd "$WORK"
export HOME=$WORK
mkdir -p deck/ppt/media silent/ppt/media decks
tone() { ffmpeg -v error -f lavfi -i "sine=frequency=$1:duration=$2" "$3"; }
tone 440 1 deck/ppt/media/media1.wav
tone 880 2 deck/ppt/media/media10.m4a
tone 660 1 deck/ppt/media/media2.mp3
ffmpeg -v error -f lavfi -i color=size=16x16:duration=1 silent/ppt/media/muted.mp4
(cd deck && zip -qr "../decks/A talk.pptx" ppt)
(cd silent && zip -qr ../decks/silent.pptx ppt)
seconds() { ffprobe -v error -show_entries format=duration -of csv=p=0 "$1" | cut -d. -f1; }

check "each track is extracted" exits 0 sax -i "decks/A talk.pptx" -a wav -o out
check "in the slides' order" test "$(for f in "out/A talk_audios"/*; do seconds "$f"; done | xargs)" = "1 1 2"
check "in the format asked for" test "$(find out -name '*.wav' | wc -l)" = 3
check "a second run takes another name" exits 0 sax -i "decks/A talk.pptx" -a wav -o out
check "and keeps the first" test -d "out/A talk_audios" -a -d "out/A talk_audios_1"

check "a directory, joined" exits 0 sax --input=decks -c --audio-format=flac --output-dir=joined
check "into one file" test "$(seconds "joined/A talk.flac")" = 4
check "nothing from a muted video" test "$(find joined -type f | wc -l)" = 1

echo no > "deck/ppt/media/media3.mp3"
(cd deck && zip -qr ../decks/partly.pptx ppt)
check "one bad track costs only itself" exits 0 sax -i decks/partly.pptx -o part
check "and is named" says media3.mp3
check "the others are there" test "$(find part -name '*.mp3' | wc -l)" = 3

# unzip takes [12] for a pattern
mkdir brackets
cp "decks/A talk.pptx" "brackets/Talk [12].pptx"
(cd silent && zip -qr "../brackets/Talk 1.pptx" ppt)
check "brackets in a name" exits 0 sax -i "brackets/Talk [12].pptx" -o brackets/out
check "are no pattern" test "$(find brackets/out -name '*.mp3' | wc -l)" = 3

mkdir -p mine/muted_audios.partial "mine/A talk_audios.partial"
echo mine > "mine/A talk_audios.partial/note"
exits 0 sax -i "decks/A talk.pptx" -o mine
check "a directory of the user's" test -f "mine/A talk_audios.partial/note" -a -d "mine/A talk_audios"
check "with the usual mode" test "$(stat -c %a "mine/A talk_audios")" = "$(stat -c %a mine)"
echo mine > "mine/A talk.tmp.mp3" && echo mine > "mine/A talk.mp3.tmp.mp3"
exits 0 sax -c -i "decks/A talk.pptx" -o mine
check "and a file" test "$(cat mine/*.tmp.mp3 | xargs)" = "mine mine"

mkdir full && chmod 500 full
if [ -w full ]; then
  echo "SKIP a directory that cannot be written: this user writes everywhere"
else
  check "a file it cannot place" exits 1 sax -c -i "decks/A talk.pptx" -o full
  check "or a directory" exits 1 sax -i "decks/A talk.pptx" -o full
fi

# The last file's header is damaged, so unzip leaves that file out.
(cd deck && zip -qr ../torn.pptx ppt/media/media1.wav && zip -qr ../torn.pptx ppt/media/media2.mp3)
at=$(LC_ALL=C grep -abo ppt/media/media2.mp3 torn.pptx | head -n 1 | cut -d: -f1)
printf XXXX | dd of=torn.pptx bs=1 seek=$((at - 30)) conv=notrunc status=none
check "a damaged archive gives what is left" exits 0 sax -i torn.pptx -o torn
check "and says that some is not" says "1 partial extraction"

# Two members of one name, of which unzip asks: several decks, as the order is find's.
(cd deck && cp ppt/media/media1.wav ppt/media/media3.wav && zip -q ../twice.pptx ppt/media/media1.wav ppt/media/media3.wav && rm ppt/media/media3.wav)
sed -i s/media3.wav/media1.wav/g twice.pptx
mkdir twice && for n in 1 2 3 4; do cp twice.pptx "twice/twice $n.pptx" && cp "decks/A talk.pptx" "twice/once $n.pptx"; done
check "a member twice in the archive" exits 0 sax -i twice -o twice-out
check "is said" says "4 partial extraction"
check "and costs no other presentation" test "$(find twice-out -mindepth 1 -maxdepth 1 | wc -l)" = 8

mkdir -p hidden/closed && cp "decks/A talk.pptx" hidden && chmod 0 hidden/closed
if [ -r hidden/closed ]; then
  echo "SKIP a directory that cannot be read: this user reads everything"
else
  check "a directory it cannot read is a failure" exits 1 sax -i hidden -o hidden-out
  check "and the others are done" test -d "hidden-out/A talk_audios"
fi
chmod 700 hidden/closed

mkdir -p option/-delete && cp "decks/A talk.pptx" option/-delete && echo mine > option/important
(cd option && exits 0 sax -i -delete -o ../option-out) || true
check "a directory named as an option of find deletes nothing" test -f option/important

real=$(command -v ffmpeg)
stub libreoffice <<< 'exit 1'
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

echo no > broken.pptx
check "a file that is no archive fails" exits 1 sax -i broken.pptx -o broken
check "an unknown format" exits 1 sax -i decks -a ogg
check "no presentation" exits 1 sax -i deck
check "no input" exits 1 sax

finish
