#!/usr/bin/env bash
# timer, as installed. -n throughout: no test sends a notification.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

export XDG_RUNTIME_DIR=$WORK/run
mkdir "$XDG_RUNTIME_DIR"
trap 'timer --kill-all > /dev/null 2>&1; rm -rf -- "$WORK"' EXIT

# the DURATION column of a background timer, which is then cancelled
duration() {
  timer -n -b "$@" > /dev/null
  timer --list | awk 'NR == 2 { print $4, $5, $6 }' | sed 's/ *$//'
  timer --kill-all > /dev/null
}

# A leading zero is decimal, whichever way the duration is given.
check "010m is ten minutes" test "$(duration 010m)" = 10m
check "08m is eight" test "$(duration 08m)" = 8m
check "--minutes 08 --seconds 010" test "$(duration --minutes 08 --seconds 010)" = "8m 10s"
check "1H20M10S" test "$(duration 1H20M10S)" = "1h 20m 10s"
check "--time=90m" test "$(duration --time=90m)" = "1h 30m"

for bad in 0s 1m1h '1h 20m' 5 -1s; do
  check "refuses $bad" exits 2 timer -n -b "$bad"
done
check "refuses --time beside --hours" exits 2 timer -n -b --time 5m --hours 1
check "none of those started" test "$(timer --list)" = "no active timers"

check "a timer in the foreground ends" exits 0 timer -n 1s

# shellcheck disable=SC2329  # `check` calls it
gone() {
  for _ in $(seq 50); do
    kill -0 "$1" 2> /dev/null || return 0
    sleep 0.1
  done
  return 1
}
timer -n -b 1h > /dev/null
timer -n -b 2h > /dev/null
pid=$(sed -n 's/^PID=//p' "$XDG_RUNTIME_DIR"/timer/1*)
check "two are listed" test "$(timer --list | wc -l)" = 3
check "one is cancelled" exits 0 timer --kill 1
check "only that one" test "$(timer --list | awk 'NR > 1 { print $1 }')" = 2
check "its process is gone" gone "$pid"
check "an unknown one is an error" exits 2 timer --kill 9
echo mine > "$XDG_RUNTIME_DIR/mine"
check "a path is no id" exits 2 timer --kill ../mine
check "and its file stays" test -f "$XDG_RUNTIME_DIR/mine"
check "the rest are cancelled" exits 0 timer --kill-all
check "none is left" test "$(timer --list)" = "no active timers"

timer -n -b 1s > /dev/null
sleep 2.5
check "one that ended is not listed" test "$(timer --list)" = "no active timers"

# A state file of a timer that died: its process id is another program's now.
sleep 60 &
other=$!
mkdir -p "$XDG_RUNTIME_DIR/timer"
printf 'END=%s\nDUR=1h\nPID=%s\nNOTIFY=0\nBEEP=0\nMODE=bg\n' "$(($(date +%s) + 3600))" "$other" > "$XDG_RUNTIME_DIR/timer/1"
check "it is not listed" test "$(timer --list)" = "no active timers"
printf 'END=%s\nDUR=1h\nPID=%s\nNOTIFY=0\nBEEP=0\nMODE=bg\n' "$(($(date +%s) + 3600))" "$other" > "$XDG_RUNTIME_DIR/timer/1"
timer --kill-all > /dev/null
printf 'END=%s\nDUR=1h\nPID=%s\nSTART=1\nNOTIFY=0\nBEEP=0\nMODE=bg\n' "$(($(date +%s) + 3600))" "$other" > "$XDG_RUNTIME_DIR/timer/1"
timer --kill-all > /dev/null
sleep 0.5 # a signal takes a moment, and Bash another to notice
check "and the other program lives" kill -0 "$other"
kill "$other"

# One started before the file held START, and another program that only has the word in its arguments.
touch "$WORK/timer-notes"
tail -f "$WORK/timer-notes" &
other=$!
printf 'END=%s\nDUR=1h\nPID=%s\nNOTIFY=0\nBEEP=0\nMODE=bg\n' "$(($(date +%s) + 3600))" "$other" > "$XDG_RUNTIME_DIR/timer/1"
timer --kill-all > /dev/null
sleep 0.5
check "a program that names a timer lives" kill -0 "$other"
kill "$other"
timer -n -b 1h > /dev/null
sleep 1
sed -i /^START=/d "$XDG_RUNTIME_DIR/timer/1"
pid=$(sed -n 's/^PID=//p' "$XDG_RUNTIME_DIR/timer/1")
check "a timer of the version before is listed" test "$(timer --list | wc -l)" = 2
check "and cancelled" exits 0 timer --kill 1
check "with its process" gone "$pid"

# Cancelled in the moment before its process has written its id: a setsid that starts it late.
stub setsid <<< 'sleep 1; exec "$@"'
script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/timer.sh
state=$XDG_RUNTIME_DIR/timer
# shellcheck disable=SC2329  # `appears` calls them
starting() { grep -qx PID=0 "$state/1"; }
# shellcheck disable=SC2329
writing() { starting && test -e "$state/.1.tmp"; }
# shellcheck disable=SC2329  # `check` calls it
appears() {
  for _ in $(seq 100); do
    if "$1" 2> /dev/null; then return 0; fi
    sleep 0.05
  done
  return 1
}
PATH="$WORK/stubs:$PATH" "$script" -n -b 1h > /dev/null
check "one that started slowly is listed at once" test "$(timer --list | wc -l)" = 2
timer --kill-all > /dev/null
PATH="$WORK/stubs:$PATH" "$script" -n -b 1h > /dev/null &
check "one is still starting" appears starting
check "and is cancelled" exits 0 timer --kill 1
sleep 2
check "and does not come back" test "$(timer --list)" = "no active timers"
rm "$WORK/stubs/setsid"
# The file as the process has read it already, when it is cancelled.
stub mv <<< 'sleep 1; exec '"$(command -v mv)"' "$@"'
PATH="$WORK/stubs:$PATH" "$script" -n -b 1h > /dev/null &
check "its process is there" appears writing
check "nor one that is writing its id" exits 0 timer --kill 1
sleep 2
check "comes back" test "$(timer --list)" = "no active timers"

# Without a runtime directory the state is in /tmp, where another user can have made its name first.
unset XDG_RUNTIME_DIR
base=/tmp/timer-$(id -u)
if [ -e "$base" ] || [ -L "$base" ]; then
  echo "SKIP a state directory that is not one's own: $base exists"
else
  mkdir -p "$WORK/victim/timer"
  echo mine > "$WORK/victim/timer/thesis.txt"
  ln -s "$WORK/victim" "$base"
  check "a state directory that is a link is refused" exits 1 timer --list
  cp "$WORK/victim/timer/thesis.txt" "$WORK/victim/timer/1"
  check "by --kill" exits 1 timer --kill 1
  check "by --kill-all too" exits 1 timer --kill-all
  check "and nothing there is deleted" test -f "$WORK/victim/timer/thesis.txt" -a -f "$WORK/victim/timer/1"
  rm "$base"
  check "one of its own is made" exits 0 timer --list
  check "for this user alone" test "$(stat -c %a "$base")" = 700
  rm -r "$base"
fi

finish
