#!/usr/bin/env bash
# bin2chd: the script itself, as the package would put its own chdman ahead of the stub.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
BIN2CHD=${BIN2CHD:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/bin2chd.sh}

# An interrupt ends the run and leaves the other games alone.
b=$WORK/chd
mkdir -p "$b"/{A,B,C} "$b/bin"
cd "$b"
cat > "$b/bin/chdman" << 'S'
#!/bin/sh
echo $$ >"$CHD_PID"
echo called >>"$CHD_PID.calls"
exec sleep 3
S
sed -i "1s|.*|#!$(command -v sh)|" "$b/bin/chdman"
chmod +x "$b/bin/chdman"
for g in A B C; do
  printf 'FILE "%s.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' "$g" > "$g/$g.cue"
  head -c 23520 /dev/zero > "$g/$g.bin"
done
export CHD_PID=$b/pid
rc=0
PATH="$b/bin:$PATH" "$BIN2CHD" --go > log 2>&1 &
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
b=$WORK/chd2
mkdir -p "$b/bin" "$b"/up/D1 "$b/flat [1]"
cd "$b"
cat > "$b/bin/chdman" << 'S'
#!/bin/sh
[ "$1" = verify ] || echo chd >"$5"
S
sed -i "1s|.*|#!$(command -v sh)|" "$b/bin/chdman"
chmod +x "$b/bin/chdman"
printf 'FILE "D1.BIN" BINARY\n' > up/D1/D1.CUE
printf 'D1/D1.CUE\n' > up/Game.m3u
for d in 1 2; do
  printf 'FILE "Disc %s.bin" BINARY\n' "$d" > "flat [1]/Disc $d.cue"
  echo "Disc $d.cue" >> "flat [1]/Flat.m3u"
  echo x > "flat [1]/Disc $d.bin"
done
echo x > up/D1/D1.BIN
PATH="$b/bin:$PATH" "$BIN2CHD" > dry 2>&1
PATH="$b/bin:$PATH" "$BIN2CHD" --go > real 2>&1
check "bin2chd takes .CUE" test -f up/D1.chd -a ! -e up/D1
check "bin2chd repoints a playlist at a .CUE" test "$(cat up/Game.m3u)" = D1.chd
check "bin2chd leaves a playlist whose CHDs land elsewhere" grep -qx 'Disc 1.cue' "flat [1]/Flat.m3u"
check "bin2chd's dry run names the playlists it will update" \
  test "$(sed -n 's/^would update m3u  //p' dry)" = "$(sed -n 's/^m3u updated  //p' real)"

# Each playlist line names its own CHD: two discs with one file name, a playlist
# above the game directory, a rerun after the playlist pass was cut off. And what
# decides a deletion: an odd file name, a flush that fails.
b2=$WORK/chd3
for d in same/CD1 same/CD2 PS1/G/D1 old/D9 odd/D1; do
  mkdir -p "$b2/$d"
  printf 'FILE "g.bin" BINARY\n' > "$b2/$d/g.cue"
  echo x > "$b2/$d/g.bin"
done
cd "$b2"
rm -r old/D9 && echo chd > old/g.chd
echo save > odd/D1/$'g.bin\ng.cue'
printf 'CD1/g.cue\r\nCD2/g.cue\r\n' > same/g.m3u
printf 'PS1/G/D1/g.cue\n./PS1/G/D1/../D1/g.cue\n' > top.m3u
echo D9/g.cue > old/g.m3u
PATH="$b/bin:$PATH" "$BIN2CHD" > dry 2>&1
PATH="$b/bin:$PATH" "$BIN2CHD" --go > real 2>&1
check "bin2chd repoints only the disc it converted" test "$(tr '\n' , < same/g.m3u)" = g.chd,CD2/g.cue, -a -f same/CD2/g.bin
check "bin2chd repoints a playlist above the game" test "$(tr '\n' , < top.m3u)" = PS1/G/g.chd,PS1/G/g.chd, -a ! -e PS1/G/D1
check "bin2chd repoints what an earlier run converted" test "$(cat old/g.m3u)" = g.chd
check "bin2chd keeps a directory with an extra file of any name" test -f odd/D1/g.bin
check "bin2chd's dry run agrees with the run" test "$(tail -n 1 dry | cut -d' ' -f1-3)" = "$(tail -n 1 real | cut -d' ' -f1-3)"
printf '#!%s\nexit 1\n' "$(command -v sh)" > "$b/bin/sync"
chmod +x "$b/bin/sync"
mkdir -p last/D1 && cp same/CD2/g.* last/D1/
PATH="$b/bin:$PATH" "$BIN2CHD" --go > real 2>&1
check "bin2chd deletes nothing it could not flush" test -f last/g.chd -a -f last/D1/g.bin

finish
