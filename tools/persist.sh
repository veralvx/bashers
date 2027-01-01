#!/usr/bin/env bash
#
# persist — make a live USB stick keep its changes. Why it works as it does: docs/tools.md.

set -euo pipefail
shopt -s inherit_errexit
export LC_ALL=C # the output of the programs is read below

PROG=${0##*/}

# In sectors of 512 bytes, the only size that is accepted
MIB=2048
MIN_SIZE=$((64 * MIB))

DEV=""
WORK="" # a directory of our own
# What inspect finds
NODES=() # the disk and its partitions
SYSTEM="" LABEL="" OPTION="" KEPT=""
TESTED=""      # not empty: its menu has a test of the whole medium
TABLE=""       # dos or gpt
READY=""       # the partition that the system uses already
START=0 SIZE=0 # of the partition to be made

usage() {
  cat << EOF
$PROG — make a live USB stick keep its changes

Usage: $PROG -d DEVICE

DEVICE is the whole disk, such as /dev/sdb, on which the ISO image of a live system was written. The
space that the image leaves free becomes a partition, in which that system keeps the changes. What is
on the disk stays as it is. $PROG shows what it will do, and asks first.

Options:
  -d, --dev DEVICE  the disk
  -h, --help        show this help

  A value can follow its option after an '=' too.

The systems, told apart by what the image holds, and what to add to the kernel's command line at every
start for them to use the partition:

  Debian, Kali      persistence (Kali's menu has an entry with it)
  Ubuntu, Mint      persistent (both from version 20 on)
  Arch              cow_label=persistence
  Fedora            rd.live.overlay=LABEL=live-overlay:/overlay
  NixOS             systemd.mount-extra=LABEL=live-home:/home:ext4

and those derived from them. NixOS keeps only /home, the others every change. openSUSE needs none of
this: it makes its own partition at the first start.

Adding a partition changes the disk, so a check of the whole medium, such as the one that Fedora's
menu starts with, fails from then on.

Exit status: 0 if the system has its partition, now or already, or the answer was not yes; 1 if the
disk is refused, or it fails; 2 for a mistake in the options.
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

parse_args() {
  while (($# > 0)); do
    case $1 in
      -d | --dev)
        [[ -n ${2-} ]] || die "option '$1' requires a value"
        [[ $2 != -* ]] || die "option '$1' was given '$2', which looks like another option"
        DEV=$2
        shift
        ;;
      -d=* | --dev=*)
        DEV=${1#*=}
        [[ -n $DEV ]] || die "option '${1%%=*}' requires a value"
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      -*) die "unknown option: $1" ;;
      *) die "unexpected argument: '$1'" ;;
    esac
    shift
  done
  [[ -n $DEV ]] || die "no disk given"
}

# ---------- what is on the disk ----------

# The names and mount points of lsblk, findmnt and swapon have their blanks as \x20.
decode() { printf '%b' "$1"; }

# identity: of this disk, plugged in this time.
identity() {
  local id
  id=$(blockdev --getdiskseq --getsize64 "$DEV") && [[ -n $id ]] || fail "cannot identify $DEV, which takes Linux 5.15"
  printf '%s' "$id"
}

# inspect: refuses a disk that is not free, or not one to add the partition to. Changes nothing.
inspect() {
  inspect_use
  inspect_image
  inspect_table
}

inspect_use() {
  local list name type mounts mount swaps swap
  [[ $(blockdev --getro "$DEV") == 0 ]] || fail "$DEV is write-protected"
  list=$(lsblk -nrpo NAME,TYPE -- "$DEV") || fail "cannot list what is on $DEV"
  NODES=()
  while read -r name type; do
    name=$(decode "$name")
    # A list of the good kinds: of the bad, the next one would get through.
    [[ $type == @(disk|part|loop) ]] || fail "$DEV has $name on it, of type $type: close that first"
    NODES+=("$name")
  done <<< "$list"

  swaps=$(swapon --show=NAME --noheadings --raw) || fail "cannot list the swap in use"
  for name in "${NODES[@]}"; do
    while read -r swap; do
      swap=$(decode "$swap")
      [[ -z $swap || ! $swap -ef $name ]] || fail "$name is in use as swap: this looks like a system's disk"
    done <<< "$swaps"
    mounts=$(mounts_of "$name")
    while read -r mount; do
      mount=$(decode "$mount")
      case $mount in
        "" | /media/* | /run/media/* | /var/run/media/*) ;;
        *) fail "$name is mounted at $mount, which is not where a desktop mounts a stick: unmount it first" ;;
      esac
    done <<< "$mounts"
  done
}

# mounts_of NODE: findmnt exits 1 for none, and for a failure too, which await_free backs up.
mounts_of() { findmnt -rno TARGET -S "$1" || (($? == 1)); }

# inspect_image: sets SYSTEM, LABEL, OPTION, KEPT and TESTED.
inspect_image() {
  local root unread="cannot read the menu of the ISO image on $DEV, or it is where $PROG does not look"
  SYSTEM="" LABEL=persistence KEPT="every change" TESTED=""
  # isosize exits 0 without one too.
  [[ $(blkid -p -n iso9660 -s TYPE -o value -- "$DEV") == iso9660 ]] ||
    fail "there is no ISO image on $DEV: write one first, with flash for instance"
  root=$(xorriso -no_rc -report_about FAILURE -indev "stdio:$DEV" -find / -maxdepth 1 2> /dev/null) ||
    fail "cannot read the ISO image on $DEV"
  root=$'\n'${root//\'/}$'\n'
  if [[ $root == *$'\n/casper\n'* && $root == *$'\n/live\n'* ]]; then
    # Mint 21.3 and LMDE 6: one is a link to the other, and the menu tells which starts
    boot_menu /boot/grub/grub.cfg || fail "$unread"
    case $(grep -oE 'boot=(casper|live)' "$WORK/menu" | sort -u) in
      boot=casper) root=$'\n/casper\n' ;;
      boot=live) root=$'\n/live\n' ;;
      *) root="" ;;
    esac
  fi
  case $root in
    *$'\n/casper\n'*) SYSTEM=Ubuntu OPTION=persistent LABEL=writable ;;
    *$'\n/live\n'*) SYSTEM=Debian OPTION=persistence ;;
    *$'\n/arch\n'*) SYSTEM=Arch OPTION=cow_label=persistence ;;
    *$'\n/LiveOS\n'*)
      boot_menu /boot/grub2/grub.cfg /EFI/BOOT/grub.cfg || fail "$unread" # AlmaLinux 9 has the second
      if grep -q 'rd\.live\.overlay\.persistent' "$WORK/menu"; then
        fail "$DEV holds an openSUSE: it makes its own partition when it is started, and needs nothing"
      elif grep -q 'rd\.live\.image' "$WORK/menu"; then # not Leap 16's installer, which has the directory too
        SYSTEM=Fedora OPTION=rd.live.overlay=LABEL=live-overlay:/overlay LABEL=live-overlay
        ! grep -q 'rd\.live\.check' "$WORK/menu" || TESTED=yes
      fi
      ;;
    *$'\n/nix-store.squashfs\n'*)
      SYSTEM=NixOS OPTION=systemd.mount-extra=LABEL=live-home:/home:ext4 LABEL=live-home
      KEPT="only /home"
      ;;
  esac
  [[ -n $SYSTEM ]] || fail "the ISO image on $DEV is of no live system that $PROG knows (see --help)"
}

# boot_menu FILE...: puts GRUB's menu, the first of these that is there, in $WORK/menu. Read as text, never
# extracted: that would make the links and directories of the stick, which can be anyone's, as root. One
# much longer than 1 MiB, which no menu is, breaks the pipe and so is refused.
boot_menu() {
  local menu
  for menu; do
    xorriso -no_rc -report_about FAILURE -osirrox on -indev "stdio:$DEV" -concat append - "$menu" -- 2> /dev/null |
      head -c 1M > "$WORK/menu" && return
  done
  return 1
}

# table: a line with the kind of the table, and one with "NODE START SIZE" for each partition; fails
# without a table.
table() {
  local dump line
  dump=$(sfdisk --dump "$DEV" 2> /dev/null) || return 1
  while read -r line; do
    if [[ $line =~ ^label:\ (.*) ]]; then
      echo "${BASH_REMATCH[1]}"
    elif [[ $line =~ ^(/[^ ]+)\ *:\ start=\ *([0-9]+),\ size=\ *([0-9]+) ]]; then
      echo "${BASH_REMATCH[*]:1:3}"
    fi
  done <<< "$dump"
}

# inspect_table: sets TABLE, READY, START and SIZE.
inspect_table() {
  local parts node start size label end limit count=0 rc
  [[ $(blockdev --getss "$DEV") == 512 ]] || fail "the sectors of $DEV are not of 512 bytes, as those of a live image"
  parts=$(table) || fail "$DEV has no partition table: its image was not made for a USB stick"
  end=$(isosize "$DEV")
  ((end > 0)) || fail "cannot tell where the ISO image on $DEV ends"
  end=$(((end + 511) / 512))
  READY=""
  {
    read -r TABLE
    while read -r node start size; do
      # Beyond what Bash counts, a size would become one that hides the partition
      ((${#start} < 16 && ${#size} < 16)) || fail "the partition table of $DEV makes no sense"
      rc=0
      label=$(blkid -p -O $((start * 512)) -S $((size * 512)) -s LABEL -o value -- "$DEV") || rc=$?
      ((rc == 0 || rc == 2)) || fail "cannot tell what is in $node" # 2: nothing that it knows
      [[ $label != "$LABEL" ]] || READY=$node
      ((start + size <= end)) || end=$((start + size))
      ((${node##*[!0-9]} > 4)) || count=$((count + 1)) # from 5 they are in an extended one
    done
  } <<< "$parts"
  [[ -z $READY ]] || return 0
  limit=$(blockdev --getsz "$DEV")
  case $TABLE in
    gpt) limit=$((limit - MIB)) ;; # its copy is at the end
    dos)
      ((count < 4)) || fail "$DEV has four partitions, and its table takes no more"
      ((limit <= 1 << 32)) || limit=$((1 << 32))
      ;;
    *) fail "the partition table of $DEV is of another kind, $TABLE" ;;
  esac
  START=$(((end + MIB - 1) / MIB * MIB))
  SIZE=$(((limit - START) / MIB * MIB))
  ((SIZE >= MIN_SIZE)) || fail "there are no $((MIN_SIZE / MIB)) MiB free on $DEV after the image and its partitions"
}

# ---------- the partition ----------

cleanup() { [[ -z $WORK ]] || rm -rf -- "$WORK"; }

# on_signals: one ends the program as if it were not caught, once it has cleaned up.
on_signals() {
  local signal
  # shellcheck disable=SC2064  # the name is expanded now on purpose
  for signal in HUP INT TERM; do trap "cleanup; trap - EXIT $signal; kill -s $signal \$\$" "$signal"; done
}

confirm() {
  local answer=""
  echo "$DEV holds a live system, $SYSTEM or one derived from it:"
  echo
  lsblk -o NAME,SIZE,TRAN,MODEL,SERIAL,LABEL,MOUNTPOINTS -- "$DEV"
  echo
  echo "A partition of $((SIZE / MIB)) MiB will be made in the space after the image, and formatted as ext4."
  echo "It keeps $KEPT, if you add an option at every start: $PROG shows it at the end."
  echo "What is on the disk stays."
  [[ -z $TESTED ]] || echo "The test of the medium that its menu offers will fail from then on, and stop the start."
  # Not stdin, so that a pipe cannot answer. Only opening it tells whether there is a terminal.
  { : < /dev/tty; } 2> /dev/null || fail "there is no terminal to ask on"
  read -rp "Type 'yes' to continue: " answer < /dev/tty || true
  [[ $answer == yes ]] && return
  echo "Nothing was changed."
  exit 0
}

unmount_all() {
  local node mounts mount
  for node in "${NODES[@]}"; do
    mounts=$(mounts_of "$node" | tac)
    while read -r mount; do
      [[ -n $mount ]] || continue
      mount=$(decode "$mount")
      umount -- "$mount" || fail "cannot unmount $mount"
    done <<< "$mounts"
  done
}

# await_free: the kernel re-reads the table of a disk of which nothing is in use, and knows uses that
# findmnt does not show. More than once, as a program can still look at what was just unmounted.
await_free() {
  local tries said
  for tries in 1 2 3 4 0; do
    said=$(blockdev --rereadpt "$DEV" 2>&1) && return
    [[ $said == *busy* ]] || return 0 # a loop device without partitions cannot be asked
    sleep "$tries"
  done
  fail "$DEV is in use by something that $PROG does not see: a container, a virtual machine, a btrfs of several disks"
}

# contents: what the system wants to find in the partition.
contents() {
  local dir=$WORK/root
  mkdir -m 755 -- "$dir"
  case $OPTION in
    persistence) echo '/ union' > "$dir/persistence.conf" ;;
    rd.live.overlay=*) mkdir -- "$dir/overlay" "$dir/ovlwork" ;;
    systemd.mount-extra=*) install -d -m 700 -o 1000 -g 100 -- "$dir/nixos" ;; # its user, and group users
  esac
}

# format: the file system comes before the partition that shows it, so that a failure leaves nothing.
format() {
  contents
  # orphan_file: the e2fsck of Debian 11 refuses it. By the descriptor that locks the disk: if it was
  # pulled out, mkfs would make a file of the name in /dev.
  mkfs.ext4 -F -m 0 -O ^orphan_file -L "$LABEL" -d "$WORK/root" \
    -E "offset=$((START * 512)),nodiscard,no_copy_xattrs,root_perms=0755" \
    /proc/self/fd/3 "$((SIZE / 2))k" || fail "cannot format the free space of $DEV: its partitions are as they were"
  [[ $SYSTEM != Fedora ]] || label_overlay
}

# label_overlay: gives the overlay the SELinux context of /, which the system takes from it, as Fedora's
# livecd-iso-to-disk does. Without one, the policy of Rocky 9 stops its own services. debugfs writes it
# whatever SELinux does here, and exits 0 even if it fails.
label_overlay() {
  local dir context=system_u:object_r:root_t:s0 fs="/proc/self/fd/3?offset=$((START * 512))"
  for dir in /overlay /ovlwork; do
    debugfs -w -R "ea_set $dir security.selinux $context" "$fs" &> /dev/null || true
    [[ $(debugfs -R "ea_get $dir security.selinux" "$fs" 2> /dev/null) == *"\"$context\""* ]] ||
      fail "cannot label the file system on $DEV for SELinux: its partitions are as they were"
  done
}

# add_partition: not interrupted. In a GPT's protective MBR, sfdisk empties the entries after the first.
# Ubuntu has an active one there, for a BIOS that wants it, and its casper restores it just so.
add_partition() {
  local said rc=0
  trap '' HUP INT TERM
  dd if="$DEV" of="$WORK/entries" bs=1 skip=462 count=48 status=none
  # --lock: the lock is ours, and it would wait for it.
  said=$(echo "start=$START, size=$SIZE, type=linux" |
    sfdisk -q --lock=no --append --wipe never --wipe-partitions never "$DEV" 2>&1) || rc=$?
  [[ $TABLE != gpt ]] || dd if="$WORK/entries" of="$DEV" bs=1 seek=462 conv=notrunc,nocreat,fsync status=none || rc=$?
  READY=$(new_node) || rc=$?
  ((rc == 0)) && [[ -n $READY ]] ||
    fail "adding the partition to $DEV failed: see 'sfdisk --list $DEV' for what is there${said:+$'\n'$said}"
  on_signals
}

new_node() {
  local parts node start size
  parts=$(table) || return 1
  while read -r node start size; do
    [[ "$start $size" != "$START $SIZE" ]] || echo "$node"
  done <<< "$parts"
}

advise() {
  cat << EOF
$READY keeps $KEPT, if this is added to the kernel's command line at every start:

  $OPTION

In the menu of the stick, choose the entry that starts the system, and add it at the end of a line:

  GNU GRUB                  press e, go to the line that starts with 'linux', then start with Ctrl-X
  systemd-boot (Arch, UEFI) press e, then start with Enter
  ISOLINUX (on a BIOS)      press Tab, then start with Enter

The keys are likely to be those of a US keyboard.
EOF
  [[ -z $TESTED ]] ||
    echo "Not on the entry that tests the medium first: that test fails now, and stops the start."
  echo "Eject $DEV before you pull it out."
}

main() {
  local id
  parse_args "$@"
  ((EUID == 0)) || fail "only root can do this: sudo $PROG ..."
  [[ -b $DEV ]] || fail "'$DEV' is not a disk"
  DEV=$(realpath -- "$DEV")
  [[ $(lsblk -ndo TYPE -- "$DEV") == @(disk|loop) ]] || fail "$DEV is not a whole disk"

  umask 022
  trap cleanup EXIT
  on_signals
  WORK=$(mktemp -d --tmpdir persist.XXXXXX)

  id=$(identity)
  inspect
  [[ -z $READY ]] || {
    echo "There is a partition with the label for this already, so none was made. If neither $PROG nor the system"
    echo "made it, it can lack what the system needs. To start over, which loses all that is in it, write the image"
    echo "again, then run $PROG again."
    echo
    advise
    exit 0
  }
  confirm

  # udev and udisks leave a disk alone while it is locked: systemd.io/BLOCK_DEVICE_LOCKING.
  udevadm settle --timeout=30 || true
  exec 3< "$DEV"
  flock -w 10 3 || fail "$DEV is locked by another program"
  # It waited for the answer: it can be another disk now, or be in use.
  [[ $(identity) == "$id" ]] || fail "$DEV is not the disk that was shown: it was plugged in again"
  inspect
  [[ -z $READY ]] || fail "$DEV has got its partition from another program"
  unmount_all
  await_free
  format
  add_partition
  exec 3<&-
  # udev skipped the disk while it was locked. No --settle: that waits for ever where no udev runs.
  udevadm trigger --action=change -- "$DEV" || true
  udevadm settle --timeout=30 || true
  echo
  advise
}

main "$@"
