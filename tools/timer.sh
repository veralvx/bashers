#!/usr/bin/env bash
#
# timer — countdown timer with optional background mode.
#
# Runs as a CLI program (not sourced; tests source it with TIMER_LIB_ONLY=1,
# which stops before main). Foreground mode repaints a three-column H/M/S
# countdown in place and shows the expected conclusion time (24h, with a +Nd
# marker when the timer crosses midnight). Background mode detaches, and the
# same command then lists and kills what is running.
#
#   timer 90m                     foreground countdown
#   timer --time=1h20m10s         same, explicit flag (with or without =)
#   timer -H 1 -M 20 -S 10        integer parts, exclusive with --time
#   timer -b 25m                  background; prints the id and ends-at
#   timer -l                      list active timers
#   timer -k 3 / timer -K         kill one / kill all
#   timer -n 10m                  no notifications
#
# Duration grammar: (Nh)(Nm)(Ns) — each unit optional, at most once, in that
# order, case-insensitive per unit, no spaces, total > 0. `90m` is fine
# (minutes are not capped at 59); `1m1h` and `1h 20m` are not.
#
# DESIGN NOTES, for the next reader:
#   * State is one file per timer under $XDG_RUNTIME_DIR/timer (0700; /tmp
#     fallback keys on the uid). A file holds END/DUR/PID/NOTIFY/MODE as
#     KEY=VALUE lines, parsed with `read` — never sourced, so a corrupt file
#     cannot execute anything.
#   * Ids are small integers, allocated with noclobber (`set -C`) so two
#     concurrent starts cannot share one.
#   * The background child is this same script re-executed with the internal
#     `--__wait ID` mode under setsid. It sleeps as `sleep N & wait $!`
#     because bash delivers a trapped signal only after the foreground child
#     exits — a bare `sleep N` would make --kill wait out the whole timer.
#   * The countdown recomputes remaining = END - now every tick instead of
#     counting down a variable, so a laptop suspend does not desynchronise
#     the display from the conclusion time.
#   * The FINISH notification goes through notify-send when it exists and is
#     silently skipped when it does not (headless, TTY session); it is sent
#     with -t 0 (never expires) so it waits to be dismissed. There is
#     deliberately no start notification — the start is the command the user
#     just typed. --disable-notifications turns the popup off; --beep adds
#     a bell sound at finish, independent of it.
#
# Exit codes: 0 ok · 1 runtime failure · 2 usage error.

set -euo pipefail
shopt -s inherit_errexit 2> /dev/null || true # bash < 4.4 lacks it; harmless if absent

PROG=${0##*/}

# $XDG_RUNTIME_DIR is per-user and 0700 already; the /tmp fallback creates
# its own 0700 parent keyed on the uid (SC2174 was right: `mkdir -p -m` sets
# the mode on the deepest directory only, so the parent is made explicitly).
STATE_BASE=${XDG_RUNTIME_DIR:-/tmp/timer-$(id -u)}
STATE_DIR=$STATE_BASE/timer

# --- set by parse_args, read by main ---
ACTION=run  # run | list | kill | kill-all | help
TIME_STR="" # the duration as the user gave it (--time or positional)
HOURS="" MINUTES="" SECONDS_ARG=""
BACKGROUND=0
NOTIFY=1
BEEP=0
KILL_ID=""
WAIT_ID="" # internal: --__wait

usage() {
  cat << EOF
$PROG — countdown timer

usage: $PROG [flags] [DURATION]

  DURATION            (Nh)(Nm)(Ns) — each part optional, in that order,
                      case-insensitive, total > 0. Examples: 90m, 1H,
                      10s, 1h20m, 1H20M10S, 22m10s.

  -t, --time DUR      the same duration, as a flag (=DUR also accepted)
  -H, --hours N       integer parts instead of a duration string;
  -M, --minutes N     combinable with each other, exclusive with
  -S, --seconds N     --time and with a bare DURATION
  -b, --background    detach; prints the timer id and conclusion time
  -l, --list          list active timers
  -k, --kill ID       cancel one timer (=ID also accepted)
  -K, --kill-all      cancel every timer
  -n, --disable-notifications
                      no finish notification for this timer
  -B, --beep          a bell sound when the timer finishes
                      (independent of -n: "-n -B" is sound-only)
  -h, --help          this text

Foreground shows an in-place H/M/S countdown with the conclusion time
below it; Ctrl-C cancels. Background timers are managed with
--list/--kill. The finish notification (when notify-send exists) never
expires on its own — dismiss it by hand.
EOF
}

die() {
  printf '%s: %s\n' "$PROG" "$1" >&2
  printf "try '%s --help'\n" "$PROG" >&2
  exit 2
}

# parse_duration STR -> echoes total seconds; returns 2 on bad grammar.
parse_duration() {
  local s=$1
  # Anchored, ordered, one capture per unit. The digits are capped at 7 per
  # unit only to keep arithmetic far from overflow; nobody times 10^7 hours.
  if [[ ! $s =~ ^([0-9]{1,7}[hH])?([0-9]{1,7}[mM])?([0-9]{1,7}[sS])?$ ]] || [[ -z $s ]]; then
    return 2
  fi
  local h=${BASH_REMATCH[1]%[hH]} m=${BASH_REMATCH[2]%[mM]} sec=${BASH_REMATCH[3]%[sS]}
  # 10#: a leading zero is not octal.
  local total=$(((10#${h:-0} * 3600) + (10#${m:-0} * 60) + 10#${sec:-0}))
  ((total > 0)) || return 2
  printf '%s\n' "$total"
}

# human_dur SECONDS -> "1h 20m 10s" (zero parts omitted; never empty)
human_dur() {
  local t=$1 out=""
  ((t / 3600 > 0)) && out+="$((t / 3600))h "
  ((t % 3600 / 60 > 0)) && out+="$((t % 3600 / 60))m "
  ((t % 60 > 0 || t == 0)) && out+="$((t % 60))s "
  printf '%s\n' "${out% }"
}

# hms SECONDS -> "H M S W": three zero-padded fields plus the column width
# (hours grow past two digits rather than truncate; the other columns keep
# pace so the header stays aligned).
hms() {
  local t=$1
  local h=$((t / 3600)) m=$((t % 3600 / 60)) s=$((t % 60))
  local w=2
  ((${#h} > w)) && w=${#h}
  printf '%0*d %0*d %0*d %d\n' "$w" "$h" "$w" "$m" "$w" "$s" "$w"
}

# ends_at NOW_EPOCH END_EPOCH -> "HH:MM:SS" plus " +Nd" when the conclusion
# falls on a later calendar day (local time — the wall clock the user will
# look at, which is also why this is day-difference, not /86400: a ten-minute
# timer over midnight is +1d).
ends_at() {
  local now=$1 end=$2
  local t d0 d1 days
  t=$(date -d "@$end" +%H:%M:%S)
  d0=$(date -d "$(date -d "@$now" +%F)" +%s)
  d1=$(date -d "$(date -d "@$end" +%F)" +%s)
  days=$(((d1 - d0) / 86400))
  if ((days > 0)); then
    printf '%s +%dd\n' "$t" "$days"
  else
    printf '%s\n' "$t"
  fi
}

notify() { # notify TITLE BODY — silent no-op without notify-send or with -n
  ((NOTIFY)) || return 0
  command -v notify-send > /dev/null 2>&1 || return 0
  # -t 0 is NOTIFY_EXPIRES_NEVER (freedesktop notification spec: an expiry
  # of zero never expires), so the finish popup stays until dismissed by
  # hand. --wait was considered for the same effect and rejected on its own
  # source: notify-send with --wait BLOCKS THE SENDER until the popup is
  # closed — the foreground timer would hang the terminal after finishing,
  # and the background child would live as long as the popup does.
  notify-send -a timer -t 0 "$1" "$2" || true
}

# beep — the --beep sound at finish: one ring, best channel that exists:
# pw-play with the freedesktop bell (TIMER_BELL is injected by the package
# wrapper as runtimeEnv; unset when running the raw script), else the
# terminal bell when there is a terminal, else silence. Independent of
# --disable-notifications on purpose: -n governs popups, -B governs sound,
# and "-n -B" (sound only) is a useful combination, not a contradiction.
beep() {
  ((BEEP)) || return 0
  if [[ -n ${TIMER_BELL:-} && -r ${TIMER_BELL:-} ]] && command -v pw-play > /dev/null 2>&1; then
    pw-play "$TIMER_BELL" 2> /dev/null && return 0
  fi
  if [[ -w /dev/tty ]]; then
    # the redirection itself can still fail between the -w test and the
    # open (tty revoked, session teardown); a bell is never worth erroring
    printf '\a' > /dev/tty 2> /dev/null || true
  fi
  return 0
}

# --- state files -------------------------------------------------------------

ensure_state_dir() {
  if [[ ! -d $STATE_BASE ]]; then
    mkdir -p "$STATE_BASE"
    chmod 700 "$STATE_BASE"
  fi
  # Anyone can make the fallback's name in /tmp first, and lead it to files that
  # --list would then delete as corrupt.
  if [[ -z ${XDG_RUNTIME_DIR:-} ]] && [[ -L $STATE_BASE || ! -O $STATE_BASE ]]; then
    printf '%s: %s is not a directory of yours\n' "$PROG" "$STATE_BASE" >&2
    exit 1
  fi
  mkdir -p "$STATE_DIR"
  chmod 700 "$STATE_DIR"
}

alloc_id() { # echoes a fresh id, file already claimed
  local i
  for ((i = 1; i < 10000; i++)); do
    if (
      set -C
      : > "$STATE_DIR/$i"
    ) 2> /dev/null; then
      printf '%s\n' "$i"
      return 0
    fi
  done
  printf '%s: no free timer id\n' "$PROG" >&2
  exit 1
}

# When a process started, in clock ticks since the boot: with its id, which is
# used again, it names one process. Nothing where there is none.
started() {
  local stat
  { read -r stat < "/proc/$1/stat"; } 2> /dev/null || return 0
  # the 22nd field, counted after the name, which can hold spaces and brackets
  read -r -a stat <<< "${stat##*) }"
  printf '%s' "${stat[19]}"
}
running() { # after read_state
  if [[ -n $R_START ]]; then
    [[ $(started "$R_PID") == "$R_START" ]]
  else # written before the file held START: by the command, alone or after its shell
    [[ $(tr '\0' ' ' 2> /dev/null < "/proc/$R_PID/cmdline") =~ ^([^ ]*bash )?([^ ]*/)?timer(\.sh)?( |$) ]]
  fi
} 2> /dev/null

write_state() { # write_state FILE END DUR PID MODE
  # Atomic: tmp + mv, because two writers exist (the parent records the
  # timer, the detached child rewrites it once to advertise its real pid)
  # and --list may read at any instant — a truncate-then-write here would
  # let a reader see a half-written file and mistake a live timer for a
  # corpse. The tmp name is dotted so the lister's glob never sees it.
  local tmp=${1%/*}/.${1##*/}.tmp
  printf 'END=%s\nDUR=%s\nPID=%s\nSTART=%s\nNOTIFY=%s\nBEEP=%s\nMODE=%s\n' \
    "$2" "$3" "$4" "$(started "$4")" "$NOTIFY" "$BEEP" "$5" > "$tmp"
  mv -f "$tmp" "$1"
}

read_state() { # read_state FILE — sets R_END R_DUR R_PID R_START R_NOTIFY R_BEEP
  R_END="" R_DUR="" R_PID="" R_START="" R_NOTIFY=1 R_BEEP=0
  local k v
  while IFS='=' read -r k v; do
    case $k in
      END) R_END=$v ;;
      DUR) R_DUR=$v ;;
      PID) R_PID=$v ;;
      START) R_START=$v ;;
      NOTIFY) R_NOTIFY=$v ;;
      BEEP) R_BEEP=$v ;;
      MODE) : ;; # stored for humans reading the file; nothing parses it yet
    esac
  done < "$1"
}

# --- actions -----------------------------------------------------------------

list_timers() {
  ensure_state_dir
  local now f id any=0
  now=$(date +%s)
  for f in "$STATE_DIR"/*; do
    [[ -e $f ]] || continue
    id=${f##*/}
    # An EMPTY file is a timer being born: alloc_id claims the name with
    # `: >` a moment before write_state fills it. Skipping (not pruning) it
    # closes a double race: a --list landing in that
    # window used to remove the claimed id, letting a second start reclaim
    # it and the first overwrite the second's state.
    [[ -s $f ]] || continue
    read_state "$f"
    # prune: corrupt (non-numeric fields would blow up the arithmetic below
    # and take --list down with them) or process gone (crash, host reboot on
    # the /tmp fallback)
    # PID 0 is the placeholder a background start writes before its child
    # advertises itself — the same being-born state as the empty file
    # above, so it is skipped, not pruned (and never handed to kill -0,
    # where 0 means "my own process group").
    [[ $R_PID == 0 ]] && continue
    if [[ ! $R_END =~ ^[0-9]+$ || ! $R_PID =~ ^[0-9]+$ ]] ||
      ! running; then
      rm -f "$f"
      continue
    fi
    # due, and its child about to ring: up to 30 s late after a suspend
    ((R_END <= now)) && continue
    if ((any == 0)); then
      printf '%-4s %-10s %-15s %s\n' ID LEFT ENDS DURATION
      any=1
    fi
    local left parts ph pm ps
    left=$((R_END - now))
    read -r ph pm ps _ <<< "$(hms "$left")"
    parts="$ph:$pm:$ps"
    printf '%-4s %-10s %-15s %s\n' "$id" "$parts" "$(ends_at "$now" "$R_END")" "$R_DUR"
  done
  ((any)) || printf 'no active timers\n'
}

kill_one() { # kill_one ID -> 0 killed, 1 no such timer
  local f=$STATE_DIR/$1 tries
  [[ -f $f ]] || return 1
  # PID 0 is the parent's placeholder, written in the instant before the
  # detached child advertises its real pid. Signalling it would be
  # `kill 0` — TERM to the CALLER'S whole process group — and removing the
  # file is not enough: the child may have read it, and would write it again.
  # So the child is given a moment to come up.
  for ((tries = 0; tries < 50; tries++)); do
    read_state "$f" 2> /dev/null || return 1
    [[ $R_PID =~ ^0?$ ]] || break
    sleep 0.1
  done
  if [[ $R_PID =~ ^[1-9][0-9]*$ ]] && running; then
    kill "$R_PID" 2> /dev/null || true
  fi
  rm -f "$f"
  printf 'timer %s cancelled\n' "$1"
}

kill_all() {
  ensure_state_dir
  local f any=0
  for f in "$STATE_DIR"/*; do
    [[ -e $f ]] || continue
    if kill_one "${f##*/}"; then any=1; fi
  done
  ((any)) || printf 'no active timers\n'
}

# Internal mode: the detached child. Sleeps out the remainder, notifies,
# removes its state file. TERM (from --kill) lands between `wait` returning
# and the trap running, so cleanup happens on every exit path.
wait_mode() {
  local f=$STATE_DIR/$WAIT_ID
  [[ -f $f ]] || exit 0
  read_state "$f"
  # Normalise the two booleans read from disk before anything arithmetic
  # sees them: this file is self-written, but a corrupt value reaching
  # (( )) would kill the child mid-finish under errexit, and a dead default
  # beats a dead child. Anything that is not the written 0/1 collapses.
  NOTIFY=1
  [[ $R_NOTIFY == 0 ]] && NOTIFY=0
  BEEP=0
  [[ $R_BEEP == 1 ]] && BEEP=1
  # shellcheck disable=SC2064  # expand $f now: the trap must survive cd/unset
  trap "rm -f '$f'" EXIT
  trap 'exit 143' TERM
  # advertise our real pid (the parent wrote a placeholder before exec)
  write_state "$f" "$R_END" "$R_DUR" "$$" bg
  local now left
  # In steps against the wall clock: one long sleep stops while suspended.
  while now=$(date +%s) && left=$((R_END - now)) && ((left > 0)); do
    sleep "$((left < 30 ? left : 30))" &
    wait $! || exit 143
  done
  notify "Timer done" "$R_DUR is up (timer $WAIT_ID)"
  beep
}

run_background() { # run_background TOTAL DUR_HUMAN
  ensure_state_dir
  local id f now end
  id=$(alloc_id)
  f=$STATE_DIR/$id
  now=$(date +%s)
  end=$((now + $1))
  write_state "$f" "$end" "$2" 0 bg
  setsid "$0" --__wait "$id" > /dev/null 2>&1 < /dev/null &
  # Until the child has written its pid, --list does not show the timer. A
  # file that is gone is a timer that rang or was cancelled already.
  local ends tries
  for ((tries = 0; tries < 100; tries++)); do
    read_state "$f" 2> /dev/null || break
    [[ $R_PID == 0 ]] || break
    sleep 0.05
  done
  ends=$(ends_at "$now" "$end")
  printf 'timer %s started in the background — %s, ends %s\n' "$id" "$2" "$ends"
}

run_foreground() { # run_foreground TOTAL DUR_HUMAN
  ensure_state_dir
  # FG_FILE/FG_TTY are deliberately NOT local: the EXIT trap fires after this
  # function has returned, when its locals no longer exist — under `set -u`
  # a local here made cleanup itself crash and leak the state file (caught
  # by the mock battery: three failures, one root cause).
  local id now end
  FG_TTY=0
  id=$(alloc_id)
  FG_FILE=$STATE_DIR/$id
  now=$(date +%s)
  end=$((now + $1))
  write_state "$FG_FILE" "$end" "$2" "$$" fg
  [[ -t 1 ]] && FG_TTY=1

  cleanup() {
    rm -f "$FG_FILE"
    ((FG_TTY)) && printf '\e[?25h' # cursor back on
    return 0
  }
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  local ends
  ends=$(ends_at "$now" "$end")

  ((FG_TTY)) && printf '\e[?25l'
  local first=1 left h m s w
  while :; do
    now=$(date +%s)
    left=$((end - now))
    ((left < 0)) && left=0
    read -r h m s w <<< "$(hms "$left")"
    if ((FG_TTY)); then
      # 4-line frame, repainted in place: header, values, gap, conclusion.
      ((first)) || printf '\e[4A'
      first=0
      printf '\r\e[2K %*s  %*s  %*s\n' "$w" H "$w" M "$w" S
      printf '\r\e[2K %s  %s  %s\n' "$h" "$m" "$s"
      printf '\r\e[2K\n'
      printf '\r\e[2Kends %s\n' "$ends"
    else
      # not a terminal: one plain line per tick — pipeable, testable
      printf 'H %s  M %s  S %s   ends %s\n' "$h" "$m" "$s" "$ends"
    fi
    ((left == 0)) && break
    sleep 1 &
    wait $! || exit 143
  done
  notify "Timer done" "$2 is up (timer $id)"
  beep
}

# --- argument parsing ---------------------------------------------------------

need_val() { # need_val FLAG VALUE-OR-EMPTY
  [[ -n ${2:-} ]] || die "$1 needs a value"
}

parse_args() {
  local positional=""
  while (($#)); do
    case $1 in
      -h | --help) ACTION=help ;;
      -t | --time)
        need_val "$1" "${2:-}"
        TIME_STR=$2
        shift
        ;;
      --time=*) TIME_STR=${1#*=} ;;
      -H | --hours)
        need_val "$1" "${2:-}"
        HOURS=$2
        shift
        ;;
      --hours=*) HOURS=${1#*=} ;;
      -M | --minutes)
        need_val "$1" "${2:-}"
        MINUTES=$2
        shift
        ;;
      --minutes=*) MINUTES=${1#*=} ;;
      -S | --seconds)
        need_val "$1" "${2:-}"
        SECONDS_ARG=$2
        shift
        ;;
      --seconds=*) SECONDS_ARG=${1#*=} ;;
      -b | --background) BACKGROUND=1 ;;
      -l | --list) ACTION=list ;;
      -k | --kill)
        need_val "$1" "${2:-}"
        ACTION='kill'
        KILL_ID=$2
        shift
        ;;
      --kill=*)
        ACTION='kill'
        KILL_ID=${1#*=}
        ;;
      -K | --kill-all) ACTION=kill-all ;;
      -n | --disable-notifications) NOTIFY=0 ;;
      -B | --beep) BEEP=1 ;;
      --__wait) # internal, undocumented: the detached child re-entering
        WAIT_ID=${2:-}
        shift
        ;;
      -*) die "unknown flag: $1" ;;
      *)
        [[ -z $positional ]] || die "more than one duration given: '$positional' and '$1'"
        positional=$1
        ;;
    esac
    shift
  done

  # -- cross-flag validation, all of it in one place --
  [[ -n $WAIT_ID ]] && {
    # Internal, but still reachable from a command line: the id becomes a
    # path under the state dir AND the argument of an rm-on-exit trap, so
    # anything but a plain number is refused before either happens.
    [[ $WAIT_ID =~ ^[0-9]+$ ]] || die "--__wait is internal and takes a numeric id"
    ACTION='wait'
    return 0
  }
  [[ $ACTION == help ]] && return 0

  local hms_given=0
  [[ -n $HOURS$MINUTES$SECONDS_ARG ]] && hms_given=1
  if [[ -n $TIME_STR && -n $positional ]]; then
    die "--time and a bare duration are the same thing — give one"
  fi
  [[ -n $positional ]] && TIME_STR=$positional
  if [[ -n $TIME_STR ]] && ((hms_given)); then
    die "--time/DURATION and --hours/--minutes/--seconds are mutually exclusive"
  fi

  if [[ $ACTION == list || $ACTION == kill || $ACTION == kill-all ]]; then
    if [[ -n $TIME_STR ]] || ((hms_given)) || ((BACKGROUND)) || ((NOTIFY == 0)) || ((BEEP)); then
      die "--list/--kill/--kill-all take no other flags"
    fi
    [[ $ACTION == kill ]] && [[ ! $KILL_ID =~ ^[0-9]+$ ]] && die "--kill takes a numeric id"
    return 0
  fi

  # ACTION=run: a duration is required, from one source
  if [[ -n $TIME_STR ]]; then
    TOTAL=$(parse_duration "$TIME_STR") ||
      die "bad duration '$TIME_STR' — grammar is (Nh)(Nm)(Ns), e.g. 90m, 1h20m10s"
  elif ((hms_given)); then
    local part
    for part in "$HOURS" "$MINUTES" "$SECONDS_ARG"; do
      [[ -z $part || $part =~ ^[0-9]+$ ]] || die "--hours/--minutes/--seconds take integers, got '$part'"
    done
    TOTAL=$(((10#${HOURS:-0} * 3600) + (10#${MINUTES:-0} * 60) + 10#${SECONDS_ARG:-0}))
    ((TOTAL > 0)) || die "that adds up to zero seconds"
  else
    die "no duration given"
  fi
}

main() {
  TOTAL=""
  parse_args "$@"
  case $ACTION in
    help) usage ;;
    list) list_timers ;;
    kill)
      ensure_state_dir
      kill_one "$KILL_ID" || die "no timer with id $KILL_ID"
      ;;
    kill-all) kill_all ;;
    wait) wait_mode ;;
    run)
      local human
      human=$(human_dur "$TOTAL")
      if ((BACKGROUND)); then
        run_background "$TOTAL" "$human"
      else
        run_foreground "$TOTAL" "$human"
      fi
      ;;
  esac
}

if [[ ${TIMER_LIB_ONLY:-0} != 1 ]]; then
  main "$@"
fi
