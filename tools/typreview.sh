#!/usr/bin/env bash

# 0. Dependency & Version Verification (Fail fast before installing traps)
if ((BASH_VERSINFO[0] < 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] < 1))); then
  echo "Error: typreview requires Bash 5.1 or newer for wait -p." >&2
  exit 1
fi

# Strict mode: exit on error, exit on undeclared variables, fail pipelines
set -euo pipefail
# Ensure command substitutions inherit the errexit (-e) trap to prevent silent failures
shopt -s inherit_errexit

# --- GLOBAL STATE FOR TRAP ARCHITECTURE ---
ZATHURA_PID=""
TYPST_PID=""
WORK_DIR=""
TMP_BASE="/dev/shm"

# --- CLEANUP & TRAPS ---
# shellcheck disable=SC2317,SC2329  # invoked only via trap: 2317=body unreachable, 2329=defn (split in shellcheck 0.10)
cleanup() {
  # Disable errexit so cleanup always runs to completion.
  # A stray failure (e.g. kill on a reaped PID, rm on a vanished dir)
  # must not abort the handler and leak the remaining resources.
  set +e

  local pids_to_wait=()
  local pid all_dead

  # 1. Send SIGTERM and collect active PIDs
  if [[ -n "${ZATHURA_PID:-}" ]]; then
    kill "$ZATHURA_PID" 2> /dev/null || true
    pids_to_wait+=("$ZATHURA_PID")
  fi

  if [[ -n "${TYPST_PID:-}" ]]; then
    kill "$TYPST_PID" 2> /dev/null || true
    pids_to_wait+=("$TYPST_PID")
  fi

  # 2. Bounded Grace Period (Max ~2 seconds)
  if ((${#pids_to_wait[@]} > 0)); then
    for _ in {1..10}; do
      all_dead=true
      for pid in "${pids_to_wait[@]}"; do
        # kill -0 checks if the process exists without sending a signal
        if kill -0 "$pid" 2> /dev/null; then
          all_dead=false
          break
        fi
      done
      [[ $all_dead == true ]] && break
      sleep 0.2
    done

    # 3. Escalate to SIGKILL for any processes that refused to die
    for pid in "${pids_to_wait[@]}"; do
      kill -9 "$pid" 2> /dev/null || true
    done

    # 4. Final reap to clear process table
    wait "${pids_to_wait[@]}" 2> /dev/null || true
  fi

  # 5. Safely prune the isolated environment
  if [[ -n "${WORK_DIR:-}" && -d "$WORK_DIR" && "$WORK_DIR" == "${TMP_BASE}/typreview_"* ]]; then
    rm -rf -- "${WORK_DIR:?}"
  fi
}

# POSIX-Compliant Signal Handling
trap cleanup EXIT
trap 'trap - INT; kill -s INT $$' INT
trap 'trap - TERM; kill -s TERM $$' TERM

usage() {
  cat << 'USAGE'
Usage: typreview [--root <path>] [--] <filename.typ>

Preview a Typst document in Zathura, recompiled as it changes.

  --root <path>  the project's root, as typst's own --root: without it, a document can use only
                 the files of its own directory and below
  -h, --help     show this help
USAGE
}

main() {
  local cmd
  for cmd in typst zathura realpath mktemp; do
    if ! type -P "$cmd" > /dev/null 2>&1; then
      echo "Error: Required command '$cmd' is not installed or not in PATH." >&2
      exit 1
    fi
  done

  # 1. Argument Parsing (Hardened with '--root=' and '--' boundary)
  local target_file=""
  local root_dir=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --root)
        if [[ $# -ge 2 ]]; then
          root_dir="$2"
          shift 2
        else
          echo "Error: --root requires a path argument." >&2
          exit 1
        fi
        ;;
      --root=*)
        root_dir="${1#*=}"
        shift
        ;;
      --)
        shift
        break
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      -*)
        echo "Error: Unknown flag '$1'" >&2
        exit 1
        ;;
      *)
        if [[ -z "$target_file" ]]; then
          target_file="$1"
          shift
        else
          echo "Error: Multiple input files not supported. Extra argument: '$1'" >&2
          exit 1
        fi
        ;;
    esac
  done

  # Process remaining positional arguments after '--'
  local arg
  for arg in "$@"; do
    if [[ -z "$target_file" ]]; then
      target_file="$arg"
    else
      echo "Error: Multiple input files not supported. Extra argument: '$arg'" >&2
      exit 1
    fi
  done

  # 2. Guard Clauses
  if [[ -z "$target_file" ]]; then
    echo "Error: No input file specified." >&2
    usage >&2
    exit 1
  fi

  if [[ ! -f "$target_file" ]]; then
    echo "Error: File '$target_file' not found." >&2
    exit 1
  fi

  # 3. Path Isolation
  local abs_path
  abs_path=$(realpath -- "$target_file")
  local base_name="${abs_path##*/}"
  local no_ext_base="${base_name%.*}"

  # Handle the edge case of a file simply named ".typ"
  [[ -z "$no_ext_base" ]] && no_ext_base="output"

  # 4. Environment Fallback
  if [[ ! -d "$TMP_BASE" ]] || [[ ! -w "$TMP_BASE" ]]; then
    TMP_BASE="${XDG_RUNTIME_DIR:-/tmp}"
  fi

  # Strip trailing slashes to prevent double-slash mismatch in cleanup trap
  TMP_BASE="${TMP_BASE%/}"

  # 5. Atomic Process Isolation (Prevent stderr contamination, use explicit bounds)
  if ! WORK_DIR=$(mktemp -d -p "$TMP_BASE" "typreview_XXXXXX" 2> /dev/null); then
    printf 'Error: Failed to create temporary directory under %s\n' "$TMP_BASE" >&2
    WORK_DIR="" # Neutralize the variable so the cleanup trap ignores it
    exit 1
  fi

  local out_pdf="${WORK_DIR}/${no_ext_base}.pdf"
  local zathura_log="${WORK_DIR}/zathura.log"

  # 6. Dynamic Arguments Payload
  local typst_args=()
  if [[ -n "$root_dir" ]]; then
    typst_args+=("--root" "$root_dir")
  fi

  # 7. Synchronous initial compile
  if ! typst compile "${typst_args[@]}" -- "$abs_path" "$out_pdf"; then
    echo "Error: Initial Typst compilation failed." >&2
    exit 1
  fi

  # 8. Launch Zathura (Isolate stdin)
  zathura "$out_pdf" < /dev/null > /dev/null 2> "$zathura_log" &
  ZATHURA_PID=$!

  # 9. Launch Typst watch (Isolate stdin)
  # Allows the compiler to stream real-time terminal feedback to the operator
  typst watch "${typst_args[@]}" -- "$abs_path" "$out_pdf" < /dev/null &
  TYPST_PID=$!

  # 10. Process Supervision Anchor
  local ended_pid=""
  local wait_status=0
  # Safely capture wait exit status to prevent set -e from instantly aborting the script
  wait -n -p ended_pid "$ZATHURA_PID" "$TYPST_PID" || wait_status=$?
  local viewer=$ZATHURA_PID watcher=$TYPST_PID
  # Its id is free for another process now, which cleanup must not signal.
  [[ "$ended_pid" != "$viewer" ]] || ZATHURA_PID=""
  [[ "$ended_pid" != "$watcher" ]] || TYPST_PID=""

  # 11. Exit Diagnostics
  if [[ -z "$ended_pid" ]]; then
    # Signals are handled directly by INT/TERM traps.
    # This branch catches edge cases like wait -n failing (127).
    printf "\n[Preview Ended] Process supervisor exited (Status: %d).\n" "$wait_status"
  elif [[ "$ended_pid" == "$viewer" ]]; then
    if [[ $wait_status -ne 0 ]]; then
      printf "\n[Preview Ended] Zathura exited with error (Exit Code: %d).\n" "$wait_status" >&2
      if [[ -s "$zathura_log" ]]; then
        echo "--- Zathura Diagnostic Log ---" >&2
        cat "$zathura_log" >&2
      fi
    else
      printf "\n[Preview Ended] Zathura viewer closed.\n"
    fi
  elif [[ "$ended_pid" == "$watcher" ]]; then
    printf "\n[Preview Ended] Typst watcher exited unexpectedly (Exit Code: %d).\n" "$wait_status" >&2
  fi

  exit "$wait_status"
}

# Execute the main function
main "$@"
