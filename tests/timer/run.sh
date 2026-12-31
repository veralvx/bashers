#!/usr/bin/env bash
# timer, as installed. -n where a notification would be sent.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

export XDG_RUNTIME_DIR=$WORK/run
state=$XDG_RUNTIME_DIR/timer
script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/timer.sh
mkdir "$XDG_RUNTIME_DIR"
trap 'XDG_RUNTIME_DIR=$WORK/run timer --kill-all > /dev/null 2>&1; rm -rf -- "$WORK"' EXIT
cd "$WORK"

# lasted COMMAND...: for how many tenths of a second it ran
lasted() {
  local from=$EPOCHREALTIME to
  "$@" > /dev/null 2>&1 || true
  to=$EPOCHREALTIME
  echo $(((${to/[.,]/} - ${from/[.,]/}) / 100000))
}
# shellcheck disable=SC2329  # `check` calls them
{
  # within SECONDS COMMAND...: it succeeds in that time
  within() {
    for _ in $(seq $((10 * $1))); do
      if "${@:2}" 2> /dev/null; then return 0; fi
      sleep 0.1
    done
    return 1
  }
  # or a zombie, which has no command line, until its parent asks for it
  gone() { test -z "$(tr -d '\0' 2> /dev/null < "/proc/$1/cmdline")"; }
  none_left() { test "$(timer --list)" = "no active timers"; }
  between() { test "$1" -ge "$2" -a "$1" -le "$3"; }
  silent() { ! grep -q -- "$1" "$WORK/.log"; }
}
# pids: of the timers, by their files
pids() { grep -hoE '(PID|pid)=[0-9]+' "$state"/* | cut -d= -f2; }

# --- the duration ---

# the DURATION column of a background timer, which is then cancelled
duration() {
  timer -n -b "$@" > /dev/null || true
  timer --list | awk 'NR == 2 { print $4, $5, $6 }' | sed 's/ *$//'
  timer --kill-all > /dev/null
}
check "010m is ten minutes" test "$(duration 010m)" = 10m
check "08m is eight" test "$(duration 08m)" = 8m
check "--minutes 08 --seconds 010" test "$(duration --minutes 08 --seconds 010)" = "8m 10s"
check "1H20M10S" test "$(duration 1H20M10S)" = "1h 20m 10s"
check "--time=90m" test "$(duration --time=90m)" = "1h 30m"
check "zeros ahead do not count as digits" test "$(duration -M 0000000005)" = 5m

while IFS= read -r wrong; do
  # shellcheck disable=SC2086  # the words are the arguments
  check "a mistake in the options: '$wrong'" exits 2 timer $wrong
done << 'END'

-n
-n -b 0s
-n -b 1m1h
-n -b 1h 20m
-n -b 5
-n -b -1s
-n -b --time 5m --hours 1
-n -b --time 5m 5m
-n -b 5m 5m
-n -b -H 0
-n -b -H 1.5
-n -b -H 5124095576030432
-n -b 12345678h
-n -b --hours= --minutes 5
-n -b --time=
-n --time -b
-n -b 5m --fast
--list --kill-all
--kill 1 --list
--kill 1 --kill 2
--kill
--kill=
--kill x
--list 5m
--list -n
END
check "none of those started" none_left
check "--help" exits 0 timer --help

# --- in the foreground ---

check "a timer in the foreground ends well" exits 0 timer -n 2s
check "a timer in the foreground counts down" test "$(awk '{ print $6 }' "$WORK/.log" | xargs)" = "02 01 00"
# late MICROSECONDS DURATION: started so far into a second of the clock, which is soon over
late() {
  local now=${EPOCHREALTIME#*[.,]}
  sleep "0.$(printf %06d $((($1 + 1000000 - 10#$now) % 1000000)))"
  lasted timer -n "$2"
}
for at in 930000 950000 965000 975000; do late "$at" 4s > "tenths$at" & done
wait
check "and never ends early" test "$(sort -n tenths* | head -1)" -ge 40
timer -n 1h > /dev/null &
pid=$!
check "one is there" within 3 test -s "$state/1"
check "it is listed" test "$(timer --list | wc -l)" = 2
check "and cancelled" exits 0 timer --kill 1
check "with its process" within 2 gone "$pid"
check "and the file of a cancelled timer" test ! -e "$state/1"
check "one that cannot print goes on" exits 0 bash -c 'timer -n 1s > /dev/full'
# A Ctrl-C goes to all that are in the foreground. By Python, as Bash starts what is in its background
# with SIGINT ignored.
cat > loop.sh << 'END'
for i in 1 2; do
  timer -n 30s > /dev/null
  echo "after $i"
done
END
python3 - > loop.log << 'END'
import os, signal, subprocess, time

loop = subprocess.Popen(
    ["bash", "loop.sh"],
    start_new_session=True,
    preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL),
)
time.sleep(1.5)
os.killpg(loop.pid, signal.SIGINT)
try:
    loop.wait(3)
except subprocess.TimeoutExpired:
    os.killpg(loop.pid, signal.SIGKILL)
    print("still there")
END
check "a Ctrl-C ends the loop that it is in" test ! -s loop.log
check "and leaves no timer" test -z "$(ls -A "$state")"
timer --kill-all > /dev/null
check "on a terminal" exits 0 script -qec "timer -n 2s" screen
check "the frame is painted in place" test "$(grep -c $'\e\\[4A' screen)" = 2
check "the cursor is not hidden, as a Ctrl-Z would leave it" test "$(grep -c '\[?25l' screen)" = 0
script -qec "timer -n 4s" screen > /dev/null &
within 3 test -s "$state/1"
sleep 1
kill -CONT "$(pids)"
wait
frames=$(grep -c 'ends ' screen) || true
check "and is painted afresh when it goes on after a Ctrl-Z" test "$(grep -c $'\e\\[4A' screen)" = "$((frames - 2))"

# --- in the background ---

timer -n -b 1h > /dev/null
timer -n -b 2h > /dev/null
pid=$(pids | head -1)
check "it needs no other process" test -z "$(pgrep -P "$pid")"
check "two are listed" test "$(timer --list | wc -l)" = 3
check "one is cancelled" exits 0 timer --kill 1
check "and not said to be unknown" silent "no timer"
check "only that one" test "$(timer --list | awk 'NR > 1 { print $1 }')" = 2
check "its process is gone" gone "$pid"
check "an unknown one fails" exits 1 timer --kill 9
check "and is said to be unknown" says "no timer with id 9"
echo mine > "$XDG_RUNTIME_DIR/mine"
check "a path is no id" exits 2 timer --kill ../mine
check "and its file stays" test -f "$XDG_RUNTIME_DIR/mine"
check "the rest are cancelled" exits 0 timer --kill-all
check "none is left" none_left

# shellcheck disable=SC2329  # `within` calls it, again if the machine takes a second for it
whole() {
  timer --kill-all > /dev/null
  timer -n -b 100h > /dev/null
  test "$(timer --list | awk 'NR == 2 { print $2 }')" = 100:00:00
}
check "a second that has begun is listed, and minutes have two digits" within 3 whole
check "one that cannot print its id has started" exits 0 bash -c 'timer -n -b 1h > /dev/full'
check "so there are two" test "$(timer --list | wc -l)" = 3
timer --kill-all > /dev/null

timer -n -b 1s > /dev/null
check "one that ended is not listed" within 3 none_left
for _ in $(seq 11); do timer -n -b 1h > /dev/null & done
wait
check "eleven at once are eleven, in their order" test "$(timer --list | awk 'NR > 1 { print $1 }' | xargs)" = "1 2 3 4 5 6 7 8 9 10 11"
timer --kill-all > /dev/null

# 255 is the one that Bash uses for its script, if it is free
bash -c 'exec 9> held 255>&9; flock 9; timer -n -b 1h > /dev/null'
check "it does not hold the caller's files" flock -n held true
check "nor its directory" test "$(readlink "/proc/$(pids)/cwd")" = /
check "its file is marked as not to be cleaned up" test -k "$state/1"
pid=$(pids)
kill -STOP "$pid"
check "one that is stopped is cancelled" exits 0 timer --kill 1
check "and is gone" gone "$pid"
kill -KILL "$pid" 2> /dev/null || true

# A logout takes its directory away and not the timer; another has its id then.
timer -n -b 3s > /dev/null
pid=$(pids)
mv "$state" "$state.old"
timer -n -b 1h > /dev/null
within 8 gone "$pid"
check "one that ends leaves the file of another with its id" test "$(timer --list | wc -l)" = 2
timer --kill-all > /dev/null

# That of a timer that died: its process id is another program's now.
sleep 60 &
other=$!
timer -n -b 1h > /dev/null
pid=$(pids)
kill -KILL "$pid"
within 2 gone "$pid"
sed -i "s/$pid/$other/" "$state/1"
check "one that died is not listed" none_left
check "nor cancelled" exits 1 timer --kill 1
check "and the other program lives" kill -0 "$other"
# Its lock is held, but its process is another here, as in a container that shares the directory.
timer -n -b 1h > /dev/null
pid=$(pids)
line=$(cat "$state/1")
echo "${line/pid=$pid/pid=$other}" > "$state/1"
(timer --kill-all > all.log 2>&1 || echo "$?" > all.status) &
all=$!
check "one that does not end is no success" exits 1 timeout 20 timer --kill 1
check "and is said not to" says "does not end"
wait "$all" || true
check "nor is it one for --kill-all" test "$(cat all.status)" = 1
check "and the process that is not a timer lives" kill -0 "$other"
kill "$pid"
within 2 gone "$pid"
check "its id is free again" test "$(timer -n -b 1h | cut -d' ' -f2)" = 1
timer --kill-all > /dev/null
# No timers: a file of someone, one of the version before, which deletes it by its name, and a bad one.
echo mine > "$state/thesis.txt"
printf 'END=%s\nDUR=1h\nPID=%s\nSTART=1\nNOTIFY=0\nBEEP=0\nMODE=bg\n' "$(($(date +%s) + 3600))" "$other" > "$state/1"
# shellcheck disable=SC2016  # the timer must not expand it either
echo 'end=a[$(touch ran)] at=1 born=1 pid=1 1h' > "$state/2"
check "other files are no timers" none_left
check "and are not cancelled" exits 0 timer --kill-all
check "which says that there are none" says "no active timers"
check "files that are no timers are not deleted" test -f "$state/thesis.txt" -a -f "$state/1" -a -f "$state/2"
check "nor is what they hold run" test ! -e ran
check "nor is their id taken" test "$(timer -n -b 1h | cut -d' ' -f2)" = 3
mkfifo "$state/4"
check "a pipe does not hold --list" exits 0 timeout 5 timer --list
kill "$other"
timer --kill-all > /dev/null
rm -f "${state:?}"/*

mkdir "it's"
XDG_RUNTIME_DIR="$WORK/it's" timer -n -b 1s > /dev/null
check "a quote in the directory's name" within 5 rmdir "it's/timer"

# --- what goes wrong at the start ---

stub setsid <<< 'exit 1'
check "one that does not start" exits 1 env PATH="$WORK/stubs:$PATH" "$script" -n -b 1h
check "one that does not start is not said to have" silent "started in the"
check "and leaves no file" test -z "$(ls -A "$state")"
rm stubs/setsid
cp "$script" by-name.sh
check "bash and the script's name start one" exits 0 bash by-name.sh -n -b 1h
check "and it is listed" test "$(timer --list | wc -l)" = 2
timer --kill-all > /dev/null
if [ "$(id -u)" = 0 ]; then
  echo "SKIP a state directory that cannot be written, or read: this user writes everywhere"
else
  mkdir -p closed/timer
  chmod 500 closed/timer
  check "a state directory that cannot be written" exits 1 env XDG_RUNTIME_DIR="$WORK/closed" timer -n -b 1h
  check "is said to be one" says "cannot write"
  chmod 300 closed/timer
  check "one that cannot be read is not an empty one" exits 1 env XDG_RUNTIME_DIR="$WORK/closed" timer --list
  chmod 700 closed/timer
fi

# --- the bell and the notification ---

# shellcheck disable=SC2016  # the stubs expand them
{
  stub notify-send <<< 'echo "$*" >> "$HOME/notified"; exec sleep 20'
  stub pw-play <<< 'echo "$1" >> "$HOME/rung"; echo "no server" >&2; exit 1'
}
# shellcheck disable=SC2329  # `exits` calls it
ring() { env HOME="$WORK" PATH="$WORK/stubs:$PATH" TIMER_BELL="$script" "$@"; }
check "a notification that hangs does not hold the timer" between "$(lasted ring "$script" 1s)" 10 150
check "it was sent, and never expires" test "$(cat notified)" = "-a timer -t 0 Timer done 1s is up (timer 1)"
rm notified
check "-n -B on no terminal" exits 0 ring setsid -w "$script" -n -B 1s
check "is the bell alone, once" test "$(cat rung)" = "$script" -a ! -e notified
check "with no word of a server that is not there" silent server
check "nor of a terminal" silent tty
check "the terminal's bell is the next best" exits 0 ring script -qec "'$script' -n -B 1s" bell
check "and rings" grep -q $'\a' bell
stub rm <<< 'exit 1'
rm rung
check "one that cannot delete its file" exits 0 ring "$script" -n -B 1s
check "rings all the same" test -s rung
rm stubs/rm rung
# shellcheck disable=SC2016  # the stub expands it
stub pw-play <<< 'echo "$1" >> "$HOME/rung"; exec sleep 30'
lasted ring "$script" -n -B 1s > tenths.bell &
within 8 test -s rung
check "one that rings is not listed" none_left
wait
check "a bell that hangs does not hold the timer" between "$(cat tenths.bell)" 10 150
stub notify-send <<< 'echo "no bus" >&2; exit 1'
check "no notification server is no failure" exits 0 ring "$script" 1s
check "nor is it said" silent bus

# --- the clock ---

if [ -n "${FAKETIME_LIBRARY-}" ]; then # nix/suites.nix has it
  # ends TIME ZONE DURATION: when a timer ends that starts then, without the seconds
  ends() {
    env LD_PRELOAD="$FAKETIME_LIBRARY" FAKETIME="@$1" TZ="$2" timer -n -b "$3" | sed 's/.*ends //' | cut -c1-5,9-
  }
  export TZ=UTC0
  check "on the same day" test "$(ends "2026-03-04 12:00:00" UTC0 20m)" = "12:20"
  check "over midnight" test "$(ends "2026-03-04 23:50:00" UTC0 20m)" = "00:10 +1d"
  check "over two" test "$(ends "2026-03-04 23:50:00" UTC0 25h)" = "00:50 +2d"
  check "over a day of 23 hours" test "$(ends "2026-03-08 01:00:00" America/New_York 23h)" = "01:00 +1d"
  check "into a day with no midnight" test "$(ends "2026-04-23 23:50:00" Africa/Cairo 20m)" = "01:10 +1d"
  unset TZ
  timer --kill-all > /dev/null
  for step in +3600 -3600; do
    echo +0 > "clock$step"
    (sleep 1.5 && echo "$step" > "clock$step") &
    # DISABLE_SHM: else it does nothing for the first program that it is loaded in
    # shellcheck disable=SC2329  # `lasted` calls it
    timed() {
      timeout 8 env LD_PRELOAD="$FAKETIME_LIBRARY" FAKETIME_TIMESTAMP_FILE="$WORK/clock$1" \
        FAKETIME_NO_CACHE=1 FAKETIME_DISABLE_SHM=1 "$(command -v timer)" -n 4s > "shown$1"
    }
    lasted timed "$step" > "stepped$step" &
  done
  wait
  check "a clock that is put forward does not end it" between "$(cat stepped+3600)" 40 75
  check "nor does it wait for one that is put back" between "$(cat stepped-3600)" 40 75
  # hours STEP: at which the timer was to end, by what it showed
  hours() { sed 's/.*ends \(..\).*/\1/' "shown$1" | uniq | wc -l; }
  check "the hour shown follows a clock put forward" between "$(hours +3600)" 2 3
  check "and one put back" between "$(hours -3600)" 2 3
else
  echo "SKIP the clock: no FAKETIME_LIBRARY"
fi

# In these, [0-9] has other digits too, and the mark of the decimals is not one byte.
if [ -n "${LOCALE_ARCHIVE-}" ]; then # nix/suites.nix has it
  check "a digit of another script is a mistake" exits 2 env LC_ALL=en_US.UTF-8 timer -n 1²s
  check "a decimal mark of another script is none" exits 0 env LC_ALL=ps_AF.UTF-8 timer -n 1s
else
  echo "SKIP other locales: no LOCALE_ARCHIVE"
fi

# --- the state directory ---

# Without a runtime directory the state is in /tmp, where another user can have made its name first.
unset XDG_RUNTIME_DIR
base=/tmp/timer-$(id -u)
if [ -e "$base" ] || [ -L "$base" ]; then
  echo "SKIP a state directory that is not one's own: $base exists"
else
  mkdir -p victim/timer
  echo mine > victim/timer/1
  ln -s "$WORK/victim" "$base"
  check "a state directory that is a link is refused" exits 1 timer --list
  check "as another's" says "is not a directory of yours"
  check "by --kill" exits 1 timer --kill 1
  check "by --kill-all" exits 1 timer --kill-all
  check "and at the start" exits 1 timer -n -b 1h
  check "and nothing there is deleted" test -f victim/timer/1
  rm "$base"
  check "one of its own is made" exits 0 timer --list
  check "for this user alone" test "$(stat -c %a "$base")" = 700
  # shellcheck disable=SC2016  # the stub expands it
  stub stat <<< "[ \"\${LC_ALL-}\" = C ] || { echo '$(id -u) diretório'; exit; }; exec $(command -v stat) \"\$@\""
  check "in another language too" exits 0 env -u LC_ALL PATH="$WORK/stubs:$PATH" "$script" --list
  check "a runtime directory by a relative path is not valid" exits 0 env XDG_RUNTIME_DIR=relative timer --list
  check "and is not made" test ! -e relative
  rm -r "${base:?}"
fi

finish
