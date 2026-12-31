#!/usr/bin/env bash
#
# timer — a countdown, in the foreground or in the background. Why it works as it does: docs/tools.md.

set -euo pipefail
LC_ALL=C # elsewhere [0-9] matches more digits, and the mark of the decimals can be any

PROG=${0##*/}

ACTION=run # list, kill or kill-all
KILL_ID=""
DURATION="" # as given
HOURS="" MINUTES="" SECS=""
TOTAL=0 # seconds
BACKGROUND=0
NOTIFY=1
BEEP=0
BASE=/tmp/timer-$EUID # without $XDG_RUNTIME_DIR, which is not valid if it is relative
[[ ${XDG_RUNTIME_DIR-} != /* ]] || BASE=$XDG_RUNTIME_DIR
STATE_DIR=$BASE/timer
STATE="" # this timer's file
LOCK=""  # the descriptor that holds its lock
FRAME=0  # whether one is on the terminal, to paint over

usage() {
  cat << EOF
$PROG — a countdown, in the foreground or in the background

Usage: $PROG [options] DURATION
       $PROG [options] [-H HOURS] [-M MINUTES] [-S SECONDS]
       $PROG --list | --kill ID | --kill-all

DURATION is hours, minutes and seconds, in that order and each optional: 90m, 1h20m, 1H20M10S.

Options:
  -t, --time DURATION          the same, as an option
  -H, --hours N                whole numbers, in place of a DURATION
  -M, --minutes N
  -S, --seconds N
  -b, --background             return at once; prints the timer's id, and when it ends
  -B, --beep                   ring a bell at the end
  -n, --disable-notifications  send no notification at the end; with -B, the bell alone
  -l, --list                   list the timers, those in the foreground too
  -k, --kill ID                cancel one
  -K, --kill-all               cancel all
  -h, --help                   show this help

  A value can follow its option after an '=' too.

The time that the computer is suspended counts, and setting the clock does not change how long a timer
lasts. One that ends while suspended rings up to 30 seconds after. The notification asks to stay until
it is dismissed, which not every desktop does. Ctrl-C cancels a timer in the foreground.

Exit status: 0 for success: the timer ended, or runs in the background, or those asked for are listed or
cancelled; 1 if it could not start, they cannot be listed, no timer has that ID, or one does not end
when cancelled; 2 for a mistake in the options.
EOF
}

err() { printf '%s: %s\n' "$PROG" "$*" >&2; }
die() {
  err "$*"
  echo "Try '$PROG --help' for usage." >&2
  exit 2
} # usage error
fail() {
  err "$*"
  exit 1
}

# ---------- options ----------

need_value() { # need_value FLAG VALUE-OR-EMPTY
  [[ -n $2 ]] || die "option '$1' requires a value"
  [[ $2 != -* ]] || die "option '$1' was given '$2', which looks like another option"
}

parse_args() {
  while (($# > 0)); do
    case $1 in
      -t | --time | -H | --hours | -M | --minutes | -S | --seconds | -k | --kill)
        need_value "$1" "${2-}"
        set_option "$1" "$2"
        shift
        ;;
      -t=* | --time=* | -H=* | --hours=* | -M=* | --minutes=* | -S=* | --seconds=* | -k=* | --kill=*)
        need_value "${1%%=*}" "${1#*=}"
        set_option "${1%%=*}" "${1#*=}"
        ;;
      -b | --background) BACKGROUND=1 ;;
      -B | --beep) BEEP=1 ;;
      -n | --disable-notifications) NOTIFY=0 ;;
      -l | --list) set_action list ;;
      -K | --kill-all) set_action kill-all ;;
      -h | --help)
        usage
        exit 0
        ;;
      -*) die "unknown option: $1" ;;
      *) set_duration "$1" ;;
    esac
    shift
  done
}

set_option() {
  case $1 in
    -t | --time) set_duration "$2" ;;
    -H | --hours) HOURS=$2 ;;
    -M | --minutes) MINUTES=$2 ;;
    -S | --seconds) SECS=$2 ;;
    *)
      set_action kill
      KILL_ID=$2
      ;;
  esac
}

set_duration() {
  [[ -z $DURATION ]] || die "more than one duration: '$DURATION' and '$1'"
  [[ -n $1 ]] || die "a duration is empty"
  DURATION=$1
}

set_action() {
  [[ $ACTION == run ]] || die "--list, --kill and --kill-all are given one at a time"
  ACTION=$1
}

# check_args: that they go together. Sets TOTAL. Seven digits each are far from an overflow.
check_args() {
  local parts=$HOURS$MINUTES$SECS part
  if [[ $ACTION != run ]]; then
    if [[ -n $DURATION$parts ]] || ((BACKGROUND || BEEP || ! NOTIFY)); then
      die "--$ACTION takes no other option"
    fi
    [[ $ACTION != kill || $KILL_ID =~ ^[0-9]+$ ]] || die "'$KILL_ID' is no timer's id, which is a number"
    return
  fi
  if [[ -n $DURATION ]]; then
    [[ -z $parts ]] || die "give a duration, or --hours, --minutes and --seconds, not both"
    [[ $DURATION =~ ^(0*([0-9]{1,7})[hH])?(0*([0-9]{1,7})[mM])?(0*([0-9]{1,7})[sS])?$ ]] ||
      die "'$DURATION' is no duration such as 90m or 1h20m10s"
    HOURS=${BASH_REMATCH[2]} MINUTES=${BASH_REMATCH[4]} SECS=${BASH_REMATCH[6]}
  elif [[ -z $parts ]]; then
    die "no duration given"
  fi
  for part in "$HOURS" "$MINUTES" "$SECS"; do
    [[ $part =~ ^(0*[0-9]{1,7})?$ ]] || die "'$part' is no whole number of up to 7 digits"
  done
  TOTAL=$((10#0$HOURS * 3600 + 10#0$MINUTES * 60 + 10#0$SECS)) # 10#: a zero ahead is not octal
  ((TOTAL > 0)) || die "the duration is zero"
}

# ---------- time, in hundredths of a second ----------

# read_uptime: sets NOW to the time since the boot, suspended or not. Unlike the hour, nobody sets it.
read_uptime() {
  local up
  read -r up _ < /proc/uptime
  NOW=$((10#${up/./}))
}

# read_clock: sets CLOCK to the hour, since 1970
read_clock() {
  local micro=${EPOCHREALTIME/[.,]/}
  CLOCK=$((micro / 10000))
}

# local_day SECONDS: sets DAY to the number of the local day. By the offset from UTC: a day can have 23
# hours, and no midnight.
local_day() {
  local offset
  printf -v offset '%(%z)T' "$1" # +hhmm
  offset="${offset:0:1}$((10#${offset:1:2} * 3600 + 10#${offset:3:2} * 60))"
  DAY=$((($1 + offset) / 86400))
}

# when LEFT END: sets WHEN to the hour that a timer ends, "HH:MM:SS", and the days until then, " +Nd".
# END is what was found at its start. It is kept, as two clocks read one after the other can give the
# second beside it, unless the clock was set since.
when() {
  local end=$2 off today
  read_clock
  off=$((CLOCK + $1 - end))
  ((off > -100 && off < 100)) || end=$((CLOCK + $1))
  printf -v WHEN '%(%H:%M:%S)T' "$((end / 100))"
  local_day "$((CLOCK / 100))"
  today=$DAY
  local_day "$((end / 100))"
  ((DAY <= today)) || WHEN+=" +$((DAY - today))d"
}

# split LEFT: sets H, M and S, of two digits or more. Rounded up: a second that has begun is shown.
split() {
  local left=$((($1 + 99) / 100))
  printf -v H '%02d' "$((left / 3600))"
  printf -v M '%02d' "$((left % 3600 / 60))"
  printf -v S '%02d' "$((left % 60))"
}

# name_duration SECONDS: sets NAME to it, as "1h 20m 10s"
name_duration() {
  local h=$(($1 / 3600)) m=$(($1 % 3600 / 60)) s=$(($1 % 60))
  NAME=""
  ((h == 0)) || NAME+=" ${h}h"
  ((m == 0)) || NAME+=" ${m}m"
  ((s == 0)) || NAME+=" ${s}s"
  NAME=${NAME# }
}

# ---------- the files of the timers ----------

# A timer has $STATE_DIR/ID and holds its lock: who has the lock owns the file, and one that nobody has
# locked is a dead timer's. A lock ends with its process, however that ends; a process's id is used again.

make_state_dir() {
  umask 077
  mkdir -p -- "$BASE" || fail "cannot make $BASE"
  # Anyone can make the name in /tmp first. In one look, as they could change it between two.
  if [[ $BASE != "${XDG_RUNTIME_DIR-}" && $(LC_ALL=C stat -c '%u %F' -- "$BASE") != "$EUID directory" ]]; then
    fail "$BASE is not a directory of yours"
  fi
  mkdir -p -- "$STATE_DIR" || fail "cannot make $STATE_DIR"
  [[ -r $STATE_DIR && -x $STATE_DIR ]] || fail "cannot read $STATE_DIR"
}

# read_birth PID: sets BIRTH to when that process started, in ticks since the boot: field 22 of its stat,
# whose second can have spaces. With the id it tells a process from a later one, and from another's in a
# container that shares the directory. Empty if there is none.
read_birth() {
  local line="" fields
  { IFS= read -r line < "/proc/$1/stat"; } 2> /dev/null || true
  read -ra fields <<< "${line##*) }"
  BIRTH=${fields[19]-}
}

# read_state FILE: sets END, ENDS_AT, BORN, PID and NAME. Fails if it is no timer's, as one of another version.
read_state() {
  local line
  { IFS= read -r line < "$1"; } 2> /dev/null || return 1
  [[ $line =~ ^end=([0-9]{1,15})\ at=([0-9]{1,15})\ born=([0-9]+)\ pid=([1-9][0-9]{0,9})\ ([0-9hms\ ]+)$ ]] || return 1
  END=$((10#${BASH_REMATCH[1]})) ENDS_AT=$((10#${BASH_REMATCH[2]})) BORN=${BASH_REMATCH[3]} PID=${BASH_REMATCH[4]}
  NAME=${BASH_REMATCH[5]}
}

# claim: takes the first free id, and sets ID, STATE and LOCK. What is not a timer's is left alone.
claim() {
  local file
  for ((ID = 1; ID < 10000; ID++)); do
    file=$STATE_DIR/$ID
    [[ ! -e $file || -f $file ]] || continue
    { exec {LOCK}>> "$file"; } 2> /dev/null || fail "cannot write in $STATE_DIR"
    # The name can lead to another file by now, if a timer ended.
    if flock -n "$LOCK" && [[ $file -ef /dev/fd/$LOCK ]] && { [[ ! -s $file ]] || read_state "$file"; }; then
      STATE=$file
      return
    fi
    exec {LOCK}>&-
  done
  fail "no free id in $STATE_DIR"
}

# release: gives up the id. Another timer can have it, if the directory was made anew after a logout.
release() {
  [[ -n $STATE ]] || return 0
  # A file that stays is a dead timer's, once the lock is gone. That must not keep this one from ringing.
  [[ ! $STATE -ef /dev/fd/$LOCK ]] || rm -f -- "$STATE" || true
  exec {LOCK}>&-
  STATE=""
}

# read_ids: sets IDS to those that have a file, in their order
read_ids() {
  local file
  mapfile -t IDS < <(
    for file in "$STATE_DIR"/*; do
      [[ ! ${file##*/} =~ ^[1-9][0-9]{0,3}$ ]] || echo "${file##*/}"
    done | sort -n
  )
}

# open_timer ID: opens its file as SEEN, and reads it. Fails if no timer has that id.
open_timer() {
  [[ -f $STATE_DIR/$1 ]] && { exec {SEEN}< "$STATE_DIR/$1"; } 2> /dev/null || return 1
  if ! flock -ns "$SEEN" && read_state "$STATE_DIR/$1"; then return 0; fi
  exec {SEEN}<&-
  return 1
}

list_timers() {
  local id left any=0
  read_ids
  for id in "${IDS[@]}"; do
    open_timer "$id" || continue
    exec {SEEN}<&-
    read_uptime
    left=$((END > NOW ? END - NOW : 0)) # due, if it was suspended, and about to ring
    split "$left"
    when "$left" "$ENDS_AT"
    ((any++)) || printf '%-4s %-10s %-15s %s\n' ID LEFT ENDS DURATION
    printf '%-4s %-10s %-15s %s\n' "$id" "$H:$M:$S" "$WHEN" "$NAME"
  done
  ((any)) || echo "no active timers"
}

# kill_timer ID: returns 1 if there is none, 2 if it does not end. It removes its file itself.
kill_timer() {
  local status=0
  open_timer "$1" || return 1
  read_birth "$PID"
  if [[ $BIRTH == "$BORN" ]]; then
    kill -s TERM "$PID" 2> /dev/null || true
    kill -s CONT "$PID" 2> /dev/null || true # a stopped one gets no other signal
  fi
  if flock -s -w 5 "$SEEN"; then
    echo "timer $1 cancelled"
  else
    err "timer $1 does not end: its process is $PID"
    status=2
  fi
  exec {SEEN}<&-
  return "$status"
}

kill_all() {
  local id status any=0 failed=0
  read_ids
  for id in "${IDS[@]}"; do
    status=0
    kill_timer "$id" || status=$?
    ((status == 1)) || any=1
    ((status < 2)) || failed=1
  done
  ((any)) || echo "no active timers"
  return "$failed"
}

# ---------- a timer ----------

# detach OPTION...: starts this script again, in a session of its own, and prints the line that it says
# once it runs. If it ends before, there is none.
detach() {
  local line
  IFS= read -r line < <(
    export TIMER_DETACHED=1
    exec setsid "$BASH" -- "$0" "$@" < /dev/null
  ) || fail "the timer did not start"
  printf '%s\n' "$line" || true # it runs, whether that can be printed or not
}

# let_go: of the caller's files, and of its directory, which could not be unmounted
let_go() {
  local fd
  unset TIMER_DETACHED
  cd /
  for fd in "/proc/$$/fd"/*; do
    fd=${fd##*/}
    ((fd < 3)) || exec {fd}>&- # that of the script too: Bash moves it to another
  done
}

paint() {
  if [[ ! -t 1 ]]; then
    printf 'H %s  M %s  S %s   ends %s\n' "$H" "$M" "$S" "$WHEN"
    return
  fi
  ((FRAME == 0)) || printf '\e[4A'
  FRAME=1
  printf '\r\e[2K %*s   M   S\n' "${#H}" H
  printf '\r\e[2K %s  %s  %s\n\r\e[2K\n\r\e[2Kends %s\n' "$H" "$M" "$S" "$WHEN"
}

ring() {
  if ((NOTIFY)); then # -t 0: it never expires. It waits for more than a minute if the server does not answer.
    timeout 5 notify-send -a timer -t 0 "Timer done" "$NAME is up (timer $ID)" > /dev/null 2>&1 &
  fi
  # nix/packages.nix sets TIMER_BELL. The terminal's bell, if there is a terminal, is the next best.
  # PipeWire without a device never ends. --foreground: a Ctrl-C ends it too.
  if ((BEEP)) && ! timeout --foreground 5 pw-play "${TIMER_BELL-}" > /dev/null 2>&1; then
    { printf '\a' > /dev/tty; } 2> /dev/null || true
  fi
  wait
}

run_timer() {
  local signal silence left step
  trap release EXIT
  # The signal again, so that the caller sees what ended the script: a loop in a shell goes on after a
  # Ctrl-C if its command only exits.
  for signal in HUP INT TERM; do
    # shellcheck disable=SC2064  # $signal is this one's now
    trap "trap - $signal; kill -s $signal \$\$" "$signal"
  done
  trap 'FRAME=0' CONT # after a Ctrl-Z, other lines are where the frame was

  # A read of a pipe that nobody writes to is a sleep that a signal ends at once, with no process.
  exec {silence}<> <(:)
  wait "$!" 2> /dev/null || true # no zombie; Bash can have forgotten it, and fails then

  claim
  name_duration "$TOTAL"
  read_uptime
  read_clock
  END=$((NOW + TOTAL * 100))
  ENDS_AT=$((CLOCK + TOTAL * 100))
  read_birth "$$"
  printf 'end=%s at=%s born=%s pid=%s %s\n' "$END" "$ENDS_AT" "$BIRTH" "$$" "$NAME" > "$STATE" || fail "cannot write $STATE"
  chmod +t -- "$STATE" # the XDG specification: not to be cleaned up while it is old
  if ((BACKGROUND)); then
    when "$((TOTAL * 100))" "$ENDS_AT"
    printf 'timer %s started in the background — %s, ends %s\n' "$ID" "$NAME" "$WHEN"
    exec > /dev/null 2>&1
  fi

  while :; do
    read_uptime
    left=$((END > NOW ? END - NOW : 0))
    if ((BACKGROUND)); then
      step=$((left < 3000 ? left : 3000)) # no longer: a sleep stands still while suspended
    else
      split "$left"
      when "$left" "$ENDS_AT"
      paint 2> /dev/null || true              # it rings even if its output is a full disk
      step=$((left % 100 ? left % 100 : 100)) # to the next whole second
    fi
    ((left > 0)) || break
    printf -v step '%d.%02d' "$((step / 100))" "$((step % 100))"
    read -r -t "$step" -u "$silence" || true
  done
  release
  ring
}

main() {
  parse_args "$@"
  check_args
  if ((BACKGROUND)); then
    if [[ -z ${TIMER_DETACHED-} ]]; then
      detach "$@"
      return
    fi
    let_go
  fi
  make_state_dir
  case $ACTION in
    list) list_timers ;;
    kill-all) kill_all ;;
    kill)
      local status=0
      kill_timer "$KILL_ID" || status=$?
      ((status != 1)) || err "no timer with id $KILL_ID"
      ((status == 0))
      ;;
    *) run_timer ;;
  esac
}

main "$@"
