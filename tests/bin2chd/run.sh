#!/usr/bin/env bash
# bin2chd: the script itself, as the package would put its own chdman ahead of a stub. The discs are
# real, and so is chdman, but for the failures it is made to have.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
BIN2CHD=${BIN2CHD:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/bin2chd.sh}
CHDMAN=$(command -v chdman)

# disc DIRECTORY [NAME [SECTORS]]: a cue and its bin
disc() {
  local name=${2:-g}
  mkdir -p "$1"
  printf 'FILE "%s.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' "$name" > "$1/$name.cue"
  head -c $((2352 * ${3:-20})) /dev/urandom > "$1/$name.bin"
}
# tree NAME: an empty working directory
tree() { mkdir "$WORK/$1" && cd "$WORK/$1" && rm -rf "$WORK/stubs"; }
stubbed() { PATH="$WORK/stubs:$PATH" "$BIN2CHD" "$@"; }

tree plain
disc one/G
"$BIN2CHD" > log 2>&1
check "a dry run by default" test -f one/G/g.bin -a ! -e one/g.chd
before=$(sha256sum < one/G/g.bin)
check "a disc" exits 0 "$BIN2CHD" --go
check "is replaced" test -f one/g.chd -a ! -e one/G
"$CHDMAN" extractcd -i one/g.chd -o back.cue -ob back.bin > /dev/null 2>&1
check "by what it was" test "$(sha256sum < back.bin)" = "$before"
rm back.*
disc one/G
check "one whose CHD exists" exits 0 "$BIN2CHD" --go
check "is left alone" test -f one/G/g.bin
tree keep
disc G
check "--keep" exits 0 "$BIN2CHD" --go --keep
check "keeps it" test -f g.chd -a -f G/g.bin -a -f G/g.cue
tree top
disc . loose
echo mine > mine
check "a cue at the top" exits 0 "$BIN2CHD" --go
check "deletes nothing" test -f mine -a -f loose.bin -a -f loose.cue
tree alone
disc . loose
check "also with nothing beside it" exits 0 "$BIN2CHD" --go
check "deletes nothing either" test -f loose.bin -a -f loose.cue

# A GD-ROM: chdman pads the tracks so that the second area starts at 45000.
tree gdrom
mkdir G
head -c $((2352 * 300)) /dev/urandom > G/1.bin
head -c $((2352 * 200)) /dev/urandom > G/2.bin
head -c $((2352 * 400)) /dev/urandom > G/3.bin
{
  printf 'REM SINGLE-DENSITY AREA\nFILE "1.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n'
  printf 'FILE "2.bin" BINARY\n  TRACK 02 AUDIO\n    INDEX 01 00:00:00\n'
  printf 'REM HIGH-DENSITY AREA\nFILE "3.bin" BINARY\n  TRACK 03 MODE1/2352\n    INDEX 01 00:00:00\n'
} > G/g.cue
check "a GD-ROM" exits 0 "$BIN2CHD" --go
check "is counted without its padding" test -f g.chd -a ! -e G

# What makes chdman's word not enough.
tree damaged
disc cut/G
head -c 16 /dev/zero >> cut/G/g.bin
disc trackless/G
printf 'FILE "h.bin" BINARY\n' >> trackless/G/g.cue
head -c 4704 /dev/urandom > trackless/G/h.bin
"$BIN2CHD" > dry 2>&1
"$BIN2CHD" --go > real 2>&1 || true
check "a bin that ends within a sector stays" test -f cut/G/g.bin
check "a bin the cue gives no track stays" test -f trackless/G/h.bin
check "the dry run says both" test "$(grep -c 'but  KEEP' dry)" = 2
disc fewer/G
stub chdman << S
[ "\$1" = info ] || exec "$CHDMAN" "\$@"
echo "TRACK:1 TYPE:MODE2_RAW SUBTYPE:NONE FRAMES:19 PREGAP:0"
S
check "a CHD of fewer frames" exits 0 stubbed --go
check "replaces nothing" test -f fewer/G/g.bin

disc sheetless/G
echo save > sheetless/G/save.cue
check "a cue that names no file" exits 1 timeout 60 "$BIN2CHD" --go
check "is not given to chdman, which would never end" test -f sheetless/G/save.cue -a -f sheetless/G/g.bin

tree trackless
disc G
printf 'FILE "g.bin" BINARY\n  TRACK 00 MODE2/2352\n' > G/g.cue
check "nor is one with no track" exits 1 timeout 20 "$BIN2CHD" --go
check "whose bin stays" test -f G/g.bin

# The frames of the bin add up without it, and the layout would go with the cue.
tree capitals
for d in T P; do disc $d; done
printf '  track 02 AUDIO\n    index 01 00:00:10\n' >> T/g.cue
sed -i 's/^ *INDEX/    pregap 00:02:00\n&/' P/g.cue
check "a track or gap not in capitals, which chdman passes over" exits 1 "$BIN2CHD" --go
check "keeps its directory" test -f T/g.bin -a -f P/g.bin
# Many lines, as a sheet of 99 tracks has: a check that ends early misses some.
tree many
for d in 1 2 3 4 5 6 7 8; do
  disc $d
  { printf '    pregap 00:02:00\n' && printf 'REM\n  TRACK 02 AUDIO\n    INDEX 01 00:00:10%.0s' {1..3000}; } >> $d/g.cue
done
exits 1 "$BIN2CHD" --go || true
check "nor does a long sheet hide it" test "$(grep -c 'not in capitals' "$WORK/.log")" = 8

# chdman fails in each way it can.
failing() { # $1 what it does, $2 the stub's script
  tree "failing-$1"
  disc G
  stub chdman <<< "$2"
  check "chdman $1: a failure" exits 1 stubbed --go
  check "chdman $1: the source stays, with no CHD" test -f G/g.bin -a -f G/g.cue -a -z "$(find . -name '*.chd*')"
}
failing "cannot create" "[ \"\$1\" != createcd ] || { \"$CHDMAN\" \"\$@\"; exit 1; }; exec \"$CHDMAN\" \"\$@\""
failing "cannot verify" "[ \"\$1\" != verify ] || exit 1; exec \"$CHDMAN\" \"\$@\""
failing "writes nothing" "[ \"\$1\" != createcd ] || : > \"\$5\""

tree appeared
disc G
stub chdman << S
[ "\$1" != createcd ] || echo save > G/new.srm
exec "$CHDMAN" "\$@"
S
check "a file that appears meanwhile" exits 0 stubbed --go
check "is not deleted" test -f G/new.srm

tree undeletable
disc G
rm=$(command -v rm)
stub rm << S
# as rm does: the others go, and the status is 1
for f; do case \$f in *G/g.bin) rc=1 ;; -*) ;; *) $rm -f -- "\$f" ;; esac; done
exit \${rc-0}
S
check "a bin that cannot be deleted" exits 0 stubbed --go
check "keeps its cue" test -f G/g.bin -a -f G/g.cue

tree unlistable
disc G
mkdir G/locked && chmod 0 G/locked
if [ -r G/locked ]; then
  echo "SKIP a directory that cannot be listed: this user reads everything"
else
  exits 0 "$BIN2CHD" --go || true
  check "a directory that cannot be listed stays" test -f G/g.bin -a -f G/g.cue -a -f g.chd
fi
chmod 700 G/locked

# An interrupt ends the run and leaves the other games alone.
tree interrupt
for g in A B C; do disc "$g" "$g"; done
export CHD_PID=$PWD/pid
stub chdman << 'S'
echo $$ >"$CHD_PID"
echo called >>"$CHD_PID.calls"
exec sleep 3
S
rc=0
PATH="$WORK/stubs:$PATH" "$BIN2CHD" --go > log 2>&1 &
pid=$!
for _ in $(seq 100); do
  [[ -s $CHD_PID ]] && break
  sleep 0.1
done
kill -TERM "$pid"
wait "$pid" || rc=$?
check "bin2chd stops on a signal (rc=$rc)" test "$rc" = 143
check "bin2chd starts no other game" test "$(wc -l < "$CHD_PID.calls")" = 1
check "bin2chd keeps every source" test -f A/A.bin -a -f B/B.bin -a -f C/C.bin
check "bin2chd leaves no partial file" test -z "$(find . -name '*.part')"

# Redump names some files .CUE, and a playlist follows its discs only
# when the CHDs land beside it. The dry run has to say what the real one does.
tree playlists
disc up/D1 D1
mv up/D1/D1.cue up/D1/D1.CUE
printf 'D1/D1.CUE\n' > up/Game.m3u
for d in 1 2; do
  disc "flat [1]" "Disc $d"
  echo "Disc $d.cue" >> "flat [1]/Flat.m3u"
done
"$BIN2CHD" > dry 2>&1
"$BIN2CHD" --go > real 2>&1
check "bin2chd takes .CUE" test -f up/D1.chd -a ! -e up/D1
check "bin2chd repoints a playlist at a .CUE" test "$(cat up/Game.m3u)" = D1.chd
check "bin2chd leaves a playlist whose CHDs land elsewhere" grep -qx 'Disc 1.cue' "flat [1]/Flat.m3u"
check "bin2chd's dry run names the playlists it will update" \
  test "$(sed -n 's/^would update m3u  //p' dry)" = "$(sed -n 's/^m3u updated  //p' real)"

# Each playlist line names its own CHD: two discs with one file name, a playlist
# above the game directory, a rerun after the playlist pass was cut off. And what
# decides a deletion: an odd file name, a flush that fails.
tree lines
for d in same/CD1 same/CD2 PS1/G/D1 odd/D1; do disc "$d"; done
mkdir old && echo chd > old/g.chd
echo save > odd/D1/$'g.cue\ng.bin'
printf 'CD1/g.cue\r\nCD2/g.cue\r\n' > same/g.m3u
printf 'PS1/G/D1/g.cue\n./PS1/G/D1/../D1/g.cue\n' > top.m3u
echo D9/g.cue > old/g.m3u
"$BIN2CHD" > dry 2>&1
"$BIN2CHD" --go > real 2>&1
check "bin2chd repoints only the disc it converted" test "$(tr '\n' , < same/g.m3u)" = g.chd,CD2/g.cue, -a -f same/CD2/g.bin
check "bin2chd repoints a playlist above the game" test "$(tr '\n' , < top.m3u)" = PS1/G/g.chd,PS1/G/g.chd, -a ! -e PS1/G/D1
check "bin2chd repoints what an earlier run converted" test "$(cat old/g.m3u)" = g.chd
check "bin2chd keeps a directory with an extra file of any name" test -f odd/D1/g.bin
check "bin2chd's dry run agrees with the run" test "$(tail -n 1 dry | cut -d' ' -f1-3)" = "$(tail -n 1 real | cut -d' ' -f1-3)"
tree flush
disc last/D1
stub sync <<< 'exit 1'
stubbed --go > real 2>&1
check "bin2chd deletes nothing it could not flush" test -f last/g.chd -a -f last/D1/g.bin

finish
