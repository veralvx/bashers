#!/usr/bin/env bash

# Strict mode: exit on error, exit on undeclared variables, fail pipelines
set -euo pipefail
# Ensure command substitutions inherit the errexit (-e) trap to prevent silent failures
shopt -s inherit_errexit

# PATH is not set here: that would override the store paths the package
# prepends. It is exactly the declared closure (docs/packaging.md).

DEV=""
TMP_MOUNT=""

die() {
  printf 'FATAL: %s\n' "$1" >&2
  exit 1
}

usage() {
  printf 'Usage: %s --dev <target_device>\n' "$0"
  printf 'Example: %s --dev /dev/sdb\n' "$0"
  exit "${1:-1}"
}

# --- CLEANUP & TRAPS ---
# shellcheck disable=SC2317,SC2329  # invoked only via trap: 2317=body unreachable, 2329=defn (split in shellcheck 0.10)
cleanup() {
  set +e

  if [[ -n "${TMP_MOUNT:-}" ]] && mountpoint -q "$TMP_MOUNT" 2> /dev/null; then
    umount -- "$TMP_MOUNT" || true
  fi
  if [[ -n "${TMP_MOUNT:-}" ]] && [[ -d "$TMP_MOUNT" ]]; then
    rmdir -- "$TMP_MOUNT" || true
  fi
}

# POSIX-Compliant Signal Handling
trap cleanup EXIT
trap 'trap - INT; kill -s INT $$' INT
trap 'trap - TERM; kill -s TERM $$' TERM

# --- DEPENDENCY CHECK ---
for cmd in sfdisk lsblk mkfs.ext4 partprobe blockdev udevadm wipefs mount umount sort realpath grep head mktemp swapon swapoff findmnt mountpoint chown chmod sync; do
  if ! command -v "$cmd" > /dev/null 2>&1; then
    die "Required command '$cmd' is not installed or not in PATH."
  fi
done

# --- ARGUMENT PARSING ---
while [[ $# -gt 0 ]]; do
  case $1 in
    --dev)
      [[ ${2:-} != "" && ${2:-} != --* ]] || die "Missing device path for --dev"
      DEV=$2
      shift 2
      ;;
    --dev=*)
      DEV=${1#*=}
      [[ -n "$DEV" ]] || die "Missing device path for --dev"
      shift
      ;;
    -h | --help)
      usage 0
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

# --- PRE-FLIGHT SECURITY CHECK ---
if ((EUID != 0)); then
  die "This pipeline must be executed as root (e.g., sudo persist ...)"
fi

# --- VALIDATION ---
[[ -n "$DEV" ]] || usage

[[ -b "$DEV" ]] || die "Target device '$DEV' is not a valid block device."

# Canonicalize paths to prevent symlink bypass attacks
DEV=$(realpath -- "$DEV")

# --- CRITICAL SAFETY CHECKS ---

# 1. Device Architecture Whitelist (Prevents bricking parts, LVMs, or crypts)
DEV_TYPE=$(lsblk -nd -o TYPE -- "$DEV" 2> /dev/null || true)
if [[ "$DEV_TYPE" != "disk" && "$DEV_TYPE" != "loop" ]]; then
  die "'$DEV' is a '$DEV_TYPE', not a raw disk. Persistence must be appended to the base block device (e.g., /dev/sdb)."
fi

# Identity of the target: device number, model, serial, size. Taken before the
# disk is shown and compared after the answer, so that a replug that reshuffles
# /dev/sdX names in between is detected. No lock, unlike flash: sfdisk takes the
# disk's own (--lock), and would wait for ours.
device_identity() {
  lsblk -nrdo 'MAJ:MIN,MODEL,SERIAL,SIZE' -- "$DEV" 2> /dev/null || true
}

# 2/3. Topology enumeration + the two safety guards, as ONE function so it can
# run TWICE. flash.sh does the same: the first call is fail-fast UX before the
# operator is asked anything, the second closes the confirm-to-write TOCTOU
# window, because a partition can be mounted (by udisks2, by a desktop, by hand)
# while the prompt sits open. The
# previous version enumerated ONCE before the prompt and then unmounted from
# that stale list afterwards — so a mount that appeared during the prompt was
# neither guarded nor unmounted, while a comment claimed the race was
# "eliminated". Populates the global DEV_NODES the unmount loop iterates.
inspect_device_topology() {
  local raw node_entry node_path node_type mnt _
  local -a sys_mounts

  if ! raw=$(lsblk -nrpo NAME,TYPE -- "$DEV" 2> /dev/null); then
    die "Failed to enumerate device topology for $DEV"
  fi
  mapfile -t DEV_NODES <<< "$raw"

  for node_entry in "${DEV_NODES[@]}"; do
    read -r node_path node_type _ <<< "$node_entry"
    [[ -n "$node_path" ]] || continue

    # ALLOW-LIST, not block-list (`lvm|crypt|raid*|mpath` would silently pass
    # dm, dmraid, linear, stratis and anything added upstream later). The only
    # node types a persistence target may carry are the disk itself, its partitions and
    # loop devices; everything else means an upper block layer is actively
    # consuming this device. flash.sh carries the same allow-list and the
    # same reasoning — enumerating "bad" types by name is how new stack
    # types slip through, and this tool rewrites a partition table.
    case "$node_type" in
      disk | part | loop) ;;
      *)
        die "Target device '$DEV' contains an active stacked block volume ($node_type on $node_path). Deactivate it first (e.g. vgchange -an / cryptsetup close / mdadm --stop). Aborting."
        ;;
    esac

    # ALLOW-LIST for mounts too, and this is the sharper of the two fixes.
    # The old guard refused only `/` and `/boot`, so a disk carrying a
    # mounted /home, /var, /nix or /srv passed inspection — and Step 1 then
    # UNMOUNTED it and rewrote the partition table underneath a running
    # system. Only canonical removable-media paths are auto-unmountable;
    # anything else is presumed to be system or user data and aborts with a
    # manual-remediation message, exactly as flash.sh does.
    mapfile -t sys_mounts < <(findmnt -rn -S "$node_path" -o TARGET 2> /dev/null || true)
    for mnt in "${sys_mounts[@]}"; do
      [[ -n "$mnt" ]] || continue
      mnt="$(printf '%b_' "$mnt")"
      mnt="${mnt%_}"

      case "$mnt" in
        /media | /media/* | /run/media | /run/media/* | /var/run/media | /var/run/media/*)
          # Safe: standard removable-media mount point; Step 1 may unmount it.
          ;;
        *)
          die "Target '$DEV' is mounted at '$mnt' (not a standard removable path). Refusing to auto-unmount potential system data. Unmount manually and retry."
          ;;
      esac
    done
  done
}

# Pre-flight inspection, so an impossible target fails before the operator is
# asked to type anything.
inspect_device_topology

# --- WARNING & CONFIRMATION ---
IDENTITY_AT_CONFIRM=$(device_identity)
printf '===========================================================\n'
printf 'WARNING: This will create a new persistence partition on %s\n' "$DEV"
printf 'It will format all remaining unallocated space as ext4.\n'
printf 'Device info:\n'
lsblk -d -p -o NAME,SIZE,MODEL -- "$DEV"
printf '===========================================================\n'

# Read the confirmation from the controlling terminal, not stdin, so that
# `echo yes | persist --dev /dev/sda` cannot bypass the human check — the same
# rule flash.sh applies for the same reason.
# Opened, not tested with -r: the node is readable by everyone, and only opening it
# fails without a terminal.
if ! { : < /dev/tty; } 2> /dev/null; then
  die "No controlling terminal available (/dev/tty does not open); refusing to repartition without explicit human confirmation."
fi
read -r -p "Are you sure you want to proceed? (Type 'yes' to continue): " confirmation < /dev/tty || confirmation=""

if [[ "${confirmation:-}" != "yes" ]]; then
  printf '\nOperation aborted by user.\n'
  exit 0
fi

# Re-inspect under the post-confirmation state: mounts and stacked layers may
# have appeared while the prompt was open, and DEV_NODES is refreshed for the
# unmount loop below.
[[ $(device_identity) == "$IDENTITY_AT_CONFIRM" ]] ||
  die "'$DEV' is not the disk it was when it was shown: a replug can rename disks. Run it again."
inspect_device_topology

# --- STEP 1: CREATE PARTITION ---
printf '\n--- Step 1: Modifying Partition Table ---\n'

# The unmount loop runs below the confirmation AND below the re-inspection
# above, which is what actually closes the remount race: the guards have just
# re-run against the current state, and DEV_NODES was refreshed by that call, so
# a partition mounted while the prompt was open is both re-checked against the
# removable-path allow-list and present in the list to be unmounted.
printf 'Quiescing device and dismantling active mounts on %s...\n' "$DEV"
for ((i = ${#DEV_NODES[@]} - 1; i >= 0; i--)); do
  read -r part _ <<< "${DEV_NODES[i]}"
  [[ -n "$part" ]] || continue

  if swapon --show=NAME --noheadings --raw 2> /dev/null | grep -Fxq -- "$part"; then
    printf ' -> Disabling swap on %s...\n' "$part"
    swapoff -- "$part" || die "Failed to disable swap on $part. Aborting."
  fi

  mapfile -t part_mounts < <(findmnt -rn -S "$part" -o TARGET 2> /dev/null | sort -r || true)
  for mnt in "${part_mounts[@]}"; do
    [[ -n "$mnt" ]] || continue
    mnt="$(printf '%b_' "$mnt")"
    mnt="${mnt%_}"

    printf ' -> Unmounting %s (mounted at %s)...\n' "$part" "$mnt"
    umount -- "$mnt" || die "Failed to unmount $mnt. Aborting."
  done
done

# A btrfs of several disks is mounted under the name of one: findmnt does not name
# the others. The kernel knows: it re-reads no table of a disk with a partition in
# use. Tried again, as udev opens what was just unmounted. A loop device without
# partition scanning cannot be asked, and says so in other words.
udevadm settle
for ((tries = 1; ; tries++)); do
  in_use=$(LC_ALL=C blockdev --rereadpt "$DEV" 2>&1) && break
  [[ "$in_use" == *busy* ]] || break
  ((tries < 5)) ||
    die "The kernel reports '$DEV' as busy: something that this script cannot see uses it (a btrfs of several disks, a container, a VM). Release it and retry."
  sleep 1
done

# Record existing partitions safely, once the kernel has them all: one that it had
# yet to read would look new below, and be formatted.
partprobe -- "$DEV" 2> /dev/null || true
udevadm settle
OLD_PARTS=$(lsblk -pln -o NAME -- "$DEV")

# Use '--wipe never' to prevent sfdisk from destroying the hybrid iso9660 signature
# Use '--lock' to prevent udevd from causing a race condition during the kernel reload
# sfdisk will append using the default Linux type (,,) compatible with both MBR and GPT
printf ',,\n' | sfdisk --force --append --wipe never --lock "$DEV"

printf 'Notifying kernel of partition table changes...\n'
partprobe -- "$DEV" 2> /dev/null || printf 'WARNING: Kernel failed to re-read partition table. Device may be busy.\n' >&2
udevadm settle

# Identify the newly created partition using strict set subtraction
CURRENT_PARTS=$(lsblk -pln -o NAME -- "$DEV")
NEW_PART=$(grep -vxFf <(printf '%s\n' "$OLD_PARTS") <<< "$CURRENT_PARTS" || true)

if [[ -z "$NEW_PART" ]]; then
  die "Failed to detect a new partition. Is the drive already full?"
fi
[[ $NEW_PART != *$'\n'* ]] ||
  die "More than one partition appeared on $DEV; not guessing which is the new one: ${NEW_PART//$'\n'/ }"

printf '✅ New partition detected: %s\n' "$NEW_PART"

# --- STEP 2: FORMAT PARTITION ---
printf '\n--- Step 2: Formatting Partition ---\n'

# Wipe the NEW partition manually here, making sfdisk's device-level wipe completely redundant
wipefs -a -- "$NEW_PART"

# ext4 tuned for removable flash: no reserved blocks (-m 0), plus -E options that
# skip discard and do eager (non-lazy) inode-table init, so the kernel isn't
# writing to the stick in the background after it's mounted.
#
# The journal is kept ON PURPOSE (matching Debian's documented persistence setup,
# which uses a plain journaled ext4). This partition holds the user's persistent
# data, and live USBs are routinely pulled without a clean unmount -- exactly the
# failure an ext4 journal recovers from; an unjournaled fs can corrupt and lose
# everything on a single yank. If flash longevity genuinely outweighs that risk
# for your workload, append "-O ^has_journal" here (or strip it later with
# `tune2fs -O ^has_journal`).
mkfs.ext4 -F -m 0 -E nodiscard,lazy_itable_init=0 -L persistence "$NEW_PART"

printf 'Synchronizing kernel states...\n'
udevadm settle

# Prevent Desktop Environments (udisks2) from corrupting the drive via automounting
mapfile -t automounts < <(findmnt -rn -S "$NEW_PART" -o TARGET 2> /dev/null | sort -r || true)
for mnt in "${automounts[@]}"; do
  [[ -n "$mnt" ]] || continue

  mnt="$(printf '%b_' "$mnt")"
  mnt="${mnt%_}"

  printf ' -> Disconnecting automounted partition: %s\n' "$mnt"
  umount -- "$mnt" || true
done

# --- STEP 3: CONFIGURE PERSISTENCE ---
printf '\n--- Step 3: Configuring Persistence Data ---\n'
TMP_MOUNT=$(mktemp -d)

# Exclusive mount ensures no background processes are writing to the drive
mount -- "$NEW_PART" "$TMP_MOUNT"

printf '/ union\n' > "$TMP_MOUNT/persistence.conf"

chown root:root "$TMP_MOUNT/persistence.conf"
chmod 644 "$TMP_MOUNT/persistence.conf"

sync

umount -- "$TMP_MOUNT"
rmdir -- "$TMP_MOUNT"
TMP_MOUNT=""

printf '\n✅ SUCCESS: Persistence partition created and configured on %s.\n' "$NEW_PART"
exit 0
