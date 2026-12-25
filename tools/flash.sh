#!/usr/bin/env bash

set -euo pipefail

# inherit_errexit and safe empty-array expansion under `set -u` both require
# Bash >= 4.4.
if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf 'FATAL: This script requires Bash >= 4.4 (found %s).\n' "${BASH_VERSION}" >&2
  exit 1
fi
# Without this a command substitution does not inherit errexit.
shopt -s inherit_errexit

# --- ENVIRONMENT ---
# PATH is not set here: that would override the store paths the package prepends
# (docs/packaging.md).
IFS=$' \t\n'
# The tool output parsed below (lsblk, findmnt, sort, file) must not depend on
# the caller's locale.
export LC_ALL=C

# --- GLOBALS ---
# Populated from CLI
IMG=""
DEV=""
THROTTLE=""
# Populated by check_device_topology (consumed by the Step-1 unmount loop)
DEV_NODES=()

die() {
  printf 'FATAL: %s\n' "$1" >&2
  exit 1
}

usage() {
  printf 'Usage: %s -i|--img <path_to_image> -d|--dev <target_device> [-t|--throttle <rate>]\n' "$0"
  printf 'Example: %s -i /path/to/nixos.iso -d /dev/sdb -t 20M\n' "$0"
}

# Decodes the \xHH sequences of lsblk/findmnt/swapon raw (-r) output. The '_'
# sentinel preserves trailing spaces and tabs through the substitution; callers
# still lose trailing newlines, which is acceptable for mount points and device
# nodes.
lsblk_decode() {
  local s
  s=$(printf '%b_' "$1")
  printf '%s' "${s%_}"
}

# Prints the MAJ:MIN device number of a block node, or nothing on failure.
# Comparing path strings would miss a mount recorded via /dev/disk/by-uuid/...
devno_of() {
  lsblk -ndro 'MAJ:MIN' -- "$1" 2> /dev/null || true
}

# Expands a filesystem's source device into every device number underneath it,
# walking device-mapper/MD 'slaves' links and loop backing files (bounded
# worklist). findmnt reports only the top device, so an image on a loop device
# or dm stack layered over the target would slip past a single comparison. Reads
# sysfs, so it works when /dev nodes of intermediate layers are missing.
source_devno_closure() {
  local start=$1 k devno bf bf_src s guard=0
  local -a queue=()
  local -A seen=()
  k=$(lsblk -ndro KNAME -- "$start" 2> /dev/null || true)
  [[ -n "$k" ]] || return 0
  queue=("$k")
  while ((${#queue[@]} > 0 && guard++ < 64)); do
    k=${queue[0]}
    queue=("${queue[@]:1}")
    [[ -n "${seen[$k]:-}" ]] && continue
    seen[$k]=1
    [[ -e "/sys/class/block/$k/dev" ]] || continue
    IFS= read -r devno < "/sys/class/block/$k/dev" || continue
    printf '%s\n' "$devno"
    # dm/MD lower layers
    for s in "/sys/class/block/$k/slaves/"*; do
      [[ -e "$s" ]] || continue
      queue+=("${s##*/}")
    done
    # loop devices: follow the backing file to the filesystem it lives on
    if [[ -r "/sys/class/block/$k/loop/backing_file" ]]; then
      bf=""
      IFS= read -r bf < "/sys/class/block/$k/loop/backing_file" || true
      # The kernel appends " (deleted)" when the backing file was unlinked. A
      # path that really ends so fails to resolve and is skipped.
      bf=${bf% (deleted)}
      if [[ -n "$bf" ]]; then
        bf_src=$(findmnt -no SOURCE --target "$bf" 2> /dev/null | head -n 1 || true)
        bf_src=${bf_src%%\[*}
        if [[ -n "$bf_src" ]]; then
          s=$(lsblk -ndro KNAME -- "$bf_src" 2> /dev/null || true)
          [[ -n "$s" ]] && queue+=("$s")
        fi
      fi
    fi
  done
}

# In-use probe via the BLKRRPART ioctl, which the kernel refuses while any
# partition is claimed: by a mount in any namespace, swap, a VM or another
# imaging tool. The other checks see only our own mount namespace.
# Returns: 0 = re-read OK (nothing holds the device), 1 = claimed (EBUSY),
#          2 = probe unsupported on this device (EINVAL/ENOTTY, e.g. a loop
#              device attached without partition scanning).
# Matching stderr is safe because LC_ALL=C is set above.
rereadpt_probe() {
  local err
  if err=$(blockdev --rereadpt "$DEV" 2>&1); then
    return 0
  fi
  case "$err" in
    *busy*) return 1 ;;
    *)
      printf '%s\n' "$err" >&2
      return 2
      ;;
  esac
}

# Identity of the target: device number, model, serial, size. Taken when the
# operator confirms and compared under the lock, so that a replug that
# reshuffles /dev/sdX names in between is detected.
device_identity() {
  lsblk -nrdo 'MAJ:MIN,MODEL,SERIAL,SIZE' -- "$DEV" 2> /dev/null || true
}

# --- ARGUMENT PARSING ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --img | -i)
      [[ ${2:-} != "" && ${2:-} != -* ]] || die "Missing path for $1"
      IMG=$2
      shift 2
      ;;
    --dev | -d)
      [[ ${2:-} != "" && ${2:-} != -* ]] || die "Missing device path for $1"
      DEV=$2
      shift 2
      ;;
    --img=*)
      IMG=${1#*=}
      [[ -n "$IMG" ]] || die "Missing path for --img"
      shift
      ;;
    --dev=*)
      DEV=${1#*=}
      [[ -n "$DEV" ]] || die "Missing device path for --dev"
      shift
      ;;
    --throttle | -t)
      # The value is optional; the default is 8M.
      if [[ ${2:-} != "" && ${2:-} != -* ]]; then
        THROTTLE="$2"
        shift 2
      else
        THROTTLE="8M"
        shift 1
      fi
      ;;
    --throttle=*)
      THROTTLE="${1#*=}"
      [[ -n "$THROTTLE" ]] || THROTTLE="8M"
      shift
      ;;
    --help | -h)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    *)
      die "Unknown parameter passed: $1"
      ;;
  esac
done

# A typo'd flag or a stray path must not be ignored silently.
[[ $# -eq 0 ]] || die "Unexpected extra argument: '$1'"

# --- PRE-FLIGHT SECURITY CHECK ---
if [[ "$(uname -s)" != "Linux" ]]; then
  die "This script is strictly for Linux. It relies on the Linux Block I/O subsystem and udev. To flash on macOS/Windows, please use a VM or a native tool."
fi

if ((EUID != 0)); then
  die "This pipeline must be executed as root (e.g., sudo flash ...)"
fi

# --- DEPENDENCY CHECK ---
for cmd in dd lsblk stat blockdev umount findmnt grep realpath cmp swapon sort head sleep sync udevadm wipefs flock file; do
  if ! command -v "$cmd" > /dev/null 2>&1; then
    die "Required command '$cmd' is not installed or not in PATH."
  fi
done

# --- VALIDATION ---
[[ -n "$IMG" && -n "$DEV" ]] || {
  usage >&2
  exit 1
}

[[ -f "$IMG" ]] || die "Image file '$IMG' not found."
[[ -b "$DEV" ]] || die "Target device '$DEV' is not a valid block device."

if [[ -n "$THROTTLE" ]]; then
  if [[ ! "$THROTTLE" =~ ^[0-9]+[kKmMgGtT]?$ ]]; then
    die "Invalid throttle rate: '$THROTTLE'. Please use a format like 500K, 8M, or 1G."
  fi

  if ! command -v pv > /dev/null 2>&1; then
    die "The '--throttle' flag requires 'pv' (Pipe Viewer), which is not installed."
  fi

  printf 'Notice: Write speed throttled to %s.\n' "$THROTTLE"
fi

IMG=$(realpath -- "$IMG")
DEV=$(realpath -- "$DEV")
readonly IMG DEV THROTTLE

IMG_MIME=$(file -b --mime-type -- "$IMG")
case "$IMG_MIME" in
  application/gzip | application/x-gzip | application/x-xz | application/x-bzip2 | \
    application/zstd | application/x-zstd | application/zip | application/x-7z-compressed | \
    application/x-lz4 | application/x-lzma | application/x-compress)
    die "Image is compressed ($IMG_MIME). Extract it first before flashing, as raw block devices cannot boot compressed byte-streams."
    ;;
esac

if [[ "$IMG" == "$DEV" ]]; then
  die "Image and Target Device resolve to the identical path ($DEV). Aborting to prevent infinite loop corruption."
fi

# Refuse to read the image from the block stack we are about to destroy.
# `--target` consumes the next argument, so no `--` separator may follow it.
IMG_SOURCE=$(findmnt -no SOURCE --target "$IMG" 2> /dev/null | head -n 1 || true)
# Bind mounts and btrfs subvolumes report "device[/subpath]": keep the device.
IMG_SOURCE=${IMG_SOURCE%%\[*}
if [[ -n "$IMG_SOURCE" ]]; then
  IMG_SOURCE=$(realpath -- "$IMG_SOURCE" 2> /dev/null || printf '%s' "$IMG_SOURCE")

  # Compared by device number, which is immune to /dev/disk/by-* symlinks and
  # mapper aliases. Non-block sources (tmpfs, overlay, network fs) are not
  # checked.
  if [[ -b "$IMG_SOURCE" ]]; then
    TARGET_TREE_DEVNOS=$(lsblk -nro 'MAJ:MIN' -- "$DEV" 2> /dev/null || true)
    while IFS= read -r img_devno; do
      [[ -n "$img_devno" ]] || continue
      if grep -Fxq -- "$img_devno" <<< "$TARGET_TREE_DEVNOS"; then
        die "Image '$IMG' resides within the block stack of target '$DEV' (via $IMG_SOURCE). Copy the image to a different filesystem first."
      fi
    done < <(source_devno_closure "$IMG_SOURCE")
  fi
fi

FLASH_STATE="PREP"

# shellcheck disable=SC2317,SC2329  # invoked only via the EXIT/INT/TERM traps (2329: defn-level twin of 2317, shellcheck 0.10+)
emergency_cleanup() {
  case "$FLASH_STATE" in
    FLASHING)
      printf '\n⚠  Flash failed or interrupted. %s is in an inconsistent state: do NOT remove it. Re-run to recover.\n' "$DEV" >&2
      ;;
    VERIFYING)
      printf '\n⚠  Verification did not finish. %s was fully written but is UNVERIFIED: re-run before trusting it.\n' "$DEV" >&2
      ;;
    SETTLING)
      printf '\n⚠  Automount cleanup did not finish. %s is flashed and verified, but check mounts (findmnt) before unplugging.\n' "$DEV" >&2
      ;;
  esac
  # PREP, VERIFY_FAILED and DONE are silent: nothing destructive has happened
  # yet, or an explicit message has already been printed.
}

# shellcheck disable=SC2317,SC2329  # invoked only via the EXIT trap (2329: defn-level twin of 2317, shellcheck 0.10+)
on_exit() {
  local rc=$?
  emergency_cleanup
  exit "$rc"
}

trap on_exit EXIT

# On INT/TERM, clean up, drop the traps and let the signal itself kill the
# shell.
trap 'emergency_cleanup; trap - INT EXIT; kill -s INT $$' INT
trap 'emergency_cleanup; trap - TERM EXIT; kill -s TERM $$' TERM

# --- CRITICAL SAFETY CHECKS ---

DEV_TYPE=$(lsblk -ndo TYPE -- "$DEV" 2> /dev/null || true)
if [[ "$DEV_TYPE" != "disk" && "$DEV_TYPE" != "loop" ]]; then
  die "'$DEV' is a '$DEV_TYPE', not a raw disk. Flash the base block device (e.g., /dev/sdb)."
fi

# What it is now, to notice below an image that is still being downloaded.
image_state() { stat -c '%s %y' -- "$IMG" 2> /dev/null || true; }
IMG_STATE=$(image_state)
IMG_SIZE=$(stat -c '%s' -- "$IMG")
((IMG_SIZE > 0)) || die "Image file '$IMG' is empty (0 bytes) - likely a failed or truncated download. Refusing to wipe the device for it."

if ! DEV_SIZE=$(lsblk -nd -b -o SIZE -- "$DEV" 2> /dev/null) || [[ -z "$DEV_SIZE" ]]; then
  die "Failed to query size of block device $DEV"
fi
readonly IMG_STATE IMG_SIZE DEV_SIZE

if ((IMG_SIZE > DEV_SIZE)); then
  die "Image size ($IMG_SIZE bytes) exceeds the target device capacity ($DEV_SIZE bytes)."
fi

# wipefs or dd would fail on a write-protected device only after FLASH_STATE is
# FLASHING, and the message would call a device that was never touched
# inconsistent.
if [[ "$(blockdev --getro "$DEV" 2> /dev/null || true)" == "1" ]]; then
  die "Target '$DEV' is write-protected (read-only). Check the physical lock switch, or clear the flag with 'blockdev --setrw $DEV'."
fi

# Called before the prompt, to fail fast, and again under the lock. Populates
# the global DEV_NODES, which the unmount loop iterates.
check_device_topology() {
  local raw_lsblk node_entry node_path node_type mnt swap_line swap_dev swap_devno target_no _
  local -a node_mounts target_devnos

  if ! raw_lsblk=$(lsblk -nrpo NAME,TYPE -- "$DEV" 2> /dev/null); then
    die "Failed to enumerate device topology for $DEV"
  fi
  mapfile -t DEV_NODES <<< "$raw_lsblk"

  for node_entry in "${DEV_NODES[@]}"; do
    read -r node_path node_type _ <<< "$node_entry"
    [[ -n "$node_path" ]] || continue

    node_path=$(lsblk_decode "$node_path")

    # Allow-list, not block-list: any other type (lvm, crypt, mpath, dm,
    # md/raid*, ...) means an upper block layer is using this device, and a list
    # of bad names misses new stack types.
    case "$node_type" in
      disk | part | loop) ;;
      *)
        die "Target device '$DEV' contains an active stacked block volume ($node_type on $node_path). Deactivate it first (e.g. vgchange -an / cryptsetup close / mdadm --stop). Aborting."
        ;;
    esac

    # Only the standard removable-media locations are unmounted automatically.
    # Anything else is presumed to be system or user data.
    mapfile -t node_mounts < <(findmnt -rn -S "$node_path" -o TARGET 2> /dev/null || true)
    for mnt in "${node_mounts[@]}"; do
      [[ -n "$mnt" ]] || continue
      mnt=$(lsblk_decode "$mnt")

      case "$mnt" in
        /media | /media/* | /run/media | /run/media/* | /var/run/media | /var/run/media/*)
          # unmounted below
          ;;
        *)
          die "Target '$DEV' is mounted at '$mnt' (Not a standard removable path). Refusing to auto-unmount potential system data. Unmount manually and retry."
          ;;
      esac
    done
  done

  # Active swap means this is almost certainly a system disk, and an automatic
  # swapoff could OOM the host: refuse. Compared by device number, so that
  # by-uuid and by-label swap entries match.
  mapfile -t target_devnos < <(lsblk -nro 'MAJ:MIN' -- "$DEV" 2> /dev/null || true)
  while IFS= read -r swap_line; do
    [[ -n "$swap_line" ]] || continue
    swap_dev=$(lsblk_decode "$swap_line")
    [[ -b "$swap_dev" ]] || continue # file-backed swap lives on a mount, covered above
    swap_devno=$(devno_of "$swap_dev")
    [[ -n "$swap_devno" ]] || continue
    for target_no in "${target_devnos[@]}"; do
      if [[ "$target_no" == "$swap_devno" ]]; then
        die "Target '$DEV' hosts ACTIVE SWAP ($swap_dev). This looks like a system disk. Run 'swapoff $swap_dev' yourself if you really mean it, then retry."
      fi
    done
  done < <(swapon --show=NAME --noheadings --raw 2> /dev/null || true)
}

# Fail fast, before the confirmation
check_device_topology

# --- WARNING & USER CONFIRMATION ---
IDENTITY_AT_CONFIRM=$(device_identity)
DEV_TRAN=$(lsblk -ndo TRAN -- "$DEV" 2> /dev/null || true)

printf '===========================================================\n'
printf 'WARNING: This will DESTROY ALL DATA on %s\n' "$DEV"
printf 'Image to flash: %s\n' "$IMG"
printf 'Device info:\n'
lsblk -d -p -o NAME,SIZE,MODEL,SERIAL,TRAN -- "$DEV"
case "$DEV_TRAN" in
  usb | mmc | "") ;;
  *)
    printf '⚠  CAUTION: transport is "%s" - this does NOT look like removable media. Triple-check the device!\n' "$DEV_TRAN"
    ;;
esac
printf '===========================================================\n'

# Not stdin, so that a pipe cannot answer
# Opened, not tested with -r: the node is readable by everyone, and only opening it
# fails without a terminal.
if ! { : < /dev/tty; } 2> /dev/null; then
  die "No controlling terminal available (/dev/tty does not open); refusing to flash without explicit human confirmation."
fi
read -r -p "Are you absolutely sure you want to proceed? (Type 'yes' to continue): " confirmation < /dev/tty || confirmation=""

if [[ "${confirmation:-}" != "yes" ]]; then
  printf '\nFlashing aborted by user.\n'
  exit 0
fi

# --- STEP 1: PREPARATION & FLASHING ---

# An exclusive advisory lock on the whole disk tells udev, udisks2 and
# util-linux helpers to back off (systemd's block-device locking convention). A
# read-only open is enough; wipefs and dd open their own fds.
exec 3< "$DEV"
# A short wait rather than -n: udevd holds this same lock briefly while it
# processes events, for instance just after the stick was plugged in.
if ! flock -w 5 3; then
  die "Target device '$DEV' is locked by another process. Aborting."
fi

# Both may have changed while the prompt was open: a replug can reshuffle
# /dev/sdX names, and mounts or stacks may have appeared.
IDENTITY_NOW=$(device_identity)
if [[ "$IDENTITY_NOW" != "$IDENTITY_AT_CONFIRM" ]]; then
  die "Device at '$DEV' changed identity between confirmation and lock (was: ${IDENTITY_AT_CONFIRM:-<none>}; now: ${IDENTITY_NOW:-<none>}). A replug likely renamed devices. Re-run and re-confirm."
fi
check_device_topology
[[ "$(image_state)" == "$IMG_STATE" ]] ||
  die "Image '$IMG' changed while the question waited. Is it still being downloaded? Nothing was written."

printf '\n--- Step 1: Flashing Image ---\n'
printf 'Quiescing device and dismantling active mounts on %s...\n' "$DEV"

for ((i = ${#DEV_NODES[@]} - 1; i >= 0; i--)); do
  read -r part _ <<< "${DEV_NODES[i]}"
  [[ -n "$part" ]] || continue

  part=$(lsblk_decode "$part")

  mapfile -t part_mounts < <(findmnt -rn -S "$part" -o TARGET 2> /dev/null | sort -r || true)

  for mnt in "${part_mounts[@]}"; do
    [[ -n "$mnt" ]] || continue
    mnt=$(lsblk_decode "$mnt")

    printf ' -> Unmounting %s (mounted at %s)...\n' "$part" "$mnt"
    umount -- "$mnt" || die "Failed to unmount $mnt. Aborting to prevent corruption."
  done
done

# The lock is advisory and findmnt sees only this mount namespace. This is the
# last check before the point of no return, so a busy device aborts here with
# the old data intact.
printf 'Verifying exclusive access (kernel-level in-use check)...\n'
RRP_SUPPORTED=1
probe_rc=0
rereadpt_probe || probe_rc=$?
case "$probe_rc" in
  0) ;;
  1)
    die "The kernel reports '$DEV' as busy. It is still claimed by something this script cannot see (a container mount, a VM, another tool). Release it and retry."
    ;;
  *)
    RRP_SUPPORTED=0
    printf 'Notice: kernel in-use probe unavailable on %s (partition rescan unsupported); relying on the lock and namespace checks.\n' "$DEV"
    ;;
esac

printf 'Deleting residual partition signatures to prevent Ghost GPT corruption...\n'
FLASH_STATE="FLASHING"
wipefs -a -- "$DEV"

# Again, now that the old table is gone: it makes the kernel drop the stale
# partition devices before dd runs, so automounters have nothing left to grab,
# and it catches any claimant that raced in during the wipe.
if ((RRP_SUPPORTED)); then
  probe_rc=0
  rereadpt_probe || probe_rc=$?
  if ((probe_rc == 1)); then
    die "'$DEV' became busy during the signature wipe. Do NOT remove it; re-run to recover."
  fi
fi

# nocreat: a disk pulled out by now would be a regular file made in /dev.
if [[ -n "$THROTTLE" ]]; then
  # No pv -c (cursor mode): it only coordinates several pv instances in one
  # pipeline, and it hangs forever on terminals that never answer the ESC[6n
  # cursor-position query (serial consoles, CI ptys).
  pv -p -t -e -a -b -W -N "Flashing $DEV" -L "$THROTTLE" "$IMG" | dd of="$DEV" bs=4M iflag=fullblock oflag=direct conv=fsync,nocreat status=none
else
  dd if="$IMG" of="$DEV" bs=4M oflag=direct conv=fsync,nocreat status=progress
fi

# dd writes the file to its end, wherever that is by now; the check below compares
# as many bytes as it had at the start.
if [[ "$(image_state)" != "$IMG_STATE" ]]; then
  die "Image '$IMG' changed while it was written. Is it still being downloaded? Run it again once it is complete."
fi

FLASH_STATE="VERIFYING"

# --- STEP 2: DATA SYNC & VERIFICATION ---
# The flock is still held, so that udisks2 cannot mount the new partitions and
# change bytes before cmp reads them back.
printf '\n--- Step 2: Integrity Check ---\n'
printf 'Forcing memory buffers to disk...\n'
blockdev --flushbufs "$DEV"
sync

printf 'Allowing USB controller to cool and finalize FTL mappings: '
for ((i = 10; i > 0; i--)); do
  printf '%d ' "$i"
  sleep 1
done
printf '0\n'

if [[ -n "$THROTTLE" ]]; then
  printf 'Running throttled real-time integrity check to prevent read-brownout...\n'
  # -S stops pv exactly at IMG_SIZE, so that it does not die of SIGPIPE.
  if pv -p -t -e -a -b -W -N "Verifying $DEV" -s "$IMG_SIZE" -S -L "$THROTTLE" "$DEV" | cmp -s -n "$IMG_SIZE" -- "$IMG" -; then
    printf '\n✅ SUCCESS: Throttled verification passed. The image was written perfectly.\n'
  else
    FLASH_STATE="VERIFY_FAILED"
    printf '\n❌ ERROR: Verification failed. The written data does not match the image.\n' >&2
    printf 'The target drive (%s) may be faulty, failing, or counterfeit.\n' "$DEV" >&2
    exec 3>&-
    exit 1
  fi
else
  printf 'Running maximum-speed real-time integrity check on %s bytes...\n' "$IMG_SIZE"
  if cmp -s -n "$IMG_SIZE" -- "$IMG" "$DEV"; then
    printf '\n✅ SUCCESS: Verification passed. The image was written perfectly.\n'
  else
    FLASH_STATE="VERIFY_FAILED"
    printf '\n❌ ERROR: Verification failed. The written data does not match the image.\n' >&2
    printf 'The target drive (%s) may be faulty, failing, or counterfeit.\n' "$DEV" >&2
    exec 3>&-
    exit 1
  fi
fi

FLASH_STATE="SETTLING"

# --- STEP 3: KERNEL SYNCHRONIZATION ---
printf '\n--- Step 3: Kernel Synchronization ---\n'
printf 'Notifying kernel of partition table changes...\n'

# While the device is still locked, which reduces races with daemons that
# respect the lock.
if ((RRP_SUPPORTED)); then
  blockdev --rereadpt "$DEV" || printf 'WARNING: Kernel failed to re-read partition table.\n' >&2
else
  printf 'Note: %s cannot rescan partitions in place; replug/reattach it to expose the new table.\n' "$DEV"
fi

# Release the lock
exec 3>&-

# udevd deferred the events that arrived while we held the lock. Its retry is
# armed by an inotify close-write watch, which closing our read-only fd never
# fires, so a change event is synthesized.
udevadm trigger --action=change -- "$DEV" 2> /dev/null || true

# Only drains the event queue (creating the /dev/sdX1 nodes); it does not
# suppress automounting.
udevadm settle --timeout=30 || true

# --- STEP 4: AUTOMOUNT DEFENSE & CLEANUP ---
printf 'Cleaning up any userspace automounts...\n'

# udisks2 or the desktop will likely automount the new partitions now. Give them
# a moment, then unmount.
sleep 2

for attempt in 1 2 3; do
  MOUNTS_FOUND=0
  mapfile -t NEW_PARTS < <(lsblk -prno NAME -- "$DEV" 2> /dev/null | sort -rV || true)

  for part in "${NEW_PARTS[@]}"; do
    [[ -n "$part" ]] || continue
    part=$(lsblk_decode "$part")

    mapfile -t automounts < <(findmnt -rn -S "$part" -o TARGET 2> /dev/null | sort -r || true)
    for mnt in "${automounts[@]}"; do
      [[ -n "$mnt" ]] || continue
      mnt=$(lsblk_decode "$mnt")

      printf ' -> [Attempt %d] Disconnecting automounted partition: %s\n' "$attempt" "$mnt"
      umount -- "$mnt" || true
      MOUNTS_FOUND=1
    done
  done

  if ((MOUNTS_FOUND == 0)); then
    break
  fi
  sleep 2
done

# Re-scan instead of trusting the last attempt: a pass that found mounts and
# removed them is a success, and an umount that silently failed is not.
scan_remaining_mounts() {
  local part mnt leftover=0
  local -a parts mounts
  mapfile -t parts < <(lsblk -prno NAME -- "$DEV" 2> /dev/null | sort -rV || true)
  for part in "${parts[@]}"; do
    [[ -n "$part" ]] || continue
    part=$(lsblk_decode "$part")
    mapfile -t mounts < <(findmnt -rn -S "$part" -o TARGET 2> /dev/null || true)
    for mnt in "${mounts[@]}"; do
      [[ -n "$mnt" ]] || continue
      mnt=$(lsblk_decode "$mnt")
      printf ' !! Still mounted: %s at %s\n' "$part" "$mnt" >&2
      leftover=1
    done
  done
  return "$leftover"
}

if ! scan_remaining_mounts; then
  printf '\n❌ ERROR: Failed to cleanly unmount all partitions. They are currently busy.\n' >&2
  printf 'Do NOT remove the device. Unmount manually before unplugging.\n' >&2
  exit 1
fi

FLASH_STATE="DONE"
printf '\nYou can now safely remove %s.\n' "$DEV"

trap - EXIT
exit 0
