# What the suites share: `check WHAT COMMAND...` runs a command that must succeed, `finish` ends
# with a failure if one did not. Sourced; $WORK is a directory of the suite's own, removed at exit.
# shellcheck shell=bash
set -euo pipefail

WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT
_failed=0

check() {
  local what=$1
  shift
  if "$@"; then
    echo "PASS $what"
  else
    echo "FAIL $what"
    _failed=$((_failed + 1))
  fi
}

# exits STATUS COMMAND...: the command ends with that status. Its output is in $WORK/.log.
exits() {
  local want=$1 got=0
  shift
  "$@" > "$WORK/.log" 2>&1 || got=$?
  [ "$got" = "$want" ] && return
  echo "exit status $got, not $want: $*" >&2
  cat "$WORK/.log" >&2
  return 1
}

says() { grep -qF -- "$1" "$WORK/.log"; }

# stub NAME: a program of that name, ahead of the real one, whose sh script is read from stdin
stub() {
  mkdir -p "$WORK/stubs"
  { echo "#!$(command -v sh)" && cat; } > "$WORK/stubs/$1"
  chmod +x "$WORK/stubs/$1"
}

finish() { exit "$((_failed > 0))"; }
