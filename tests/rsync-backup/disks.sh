#!/usr/bin/env bash
# rsync-backup to the file systems of USB sticks, on /dev/vdc, which it overwrites: only ever as root in
# the virtual machine of nix/vm-tests.nix.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
disk=/dev/vdc
me=$(id -u nobody)

cd "$WORK"
chmod 755 .
mkdir -p src/old stick home
echo 1 > src/a && ln src/a src/hard && ln -s a src/soft && echo gone > src/old/f && chmod 750 src/old
touch -d '2001-01-01 00:00:01.123456789' src/a # FAT has even seconds only, and NTFS units of 100 ns
chown -R "$me" src home

# The suite before leaves partitions, and mkfs refuses a disk while the kernel has them: wipefs -f does not
# have it read the table again. udev, which would in time, takes this lock too:
# https://systemd.io/BLOCK_DEVICE_LOCKING/
wipe() {
  udevadm settle
  # shellcheck disable=SC2016  # the inner shell expands it
  flock "$disk" bash -ec 'wipefs -qaf "$1"; blockdev --rereadpt "$1"' - "$disk"
}

# on TYPE OPTIONS MAKE...: as an ordinary user, to a disk that holds it, mounted with OPTIONS
on() {
  local type=$1 options=$2
  shift 2
  echo "$type"
  wipe
  "$@" "$disk" > /dev/null
  udevadm trigger --settle "$disk"
  mount -t "$type" -o "$options" "$disk" stick
  check "is $(findmnt -no FSTYPE stick)" mkdir stick/backup
  chown "$me" stick/backup 2> /dev/null || true
  backup=(setpriv --reuid "$me" --clear-groups env "HOME=$WORK/home" rsync-backup --prune -t stick/backup src)
  check "a backup" exits 0 "${backup[@]}"
  check "has the files" cmp src/a stick/backup/src/hard
  check "the next one" exits 0 "${backup[@]}" -n
  check "copies nothing again" test "$(grep -c '^>f' "$WORK/.log")" = 0
  mv src/old src/new
  check "a directory that was moved" exits 0 "${backup[@]}"
  check "moves" test -f stick/backup/src/new/f -a ! -e stick/backup/src/old
  mv src/new src/old
  # If it ignores case, the old name is the new one's too
  mv src/a src/A && mv src/old src/Old
  check "names that change in case only" exits 0 "${backup[@]}"
  check "keep their files" cmp src/A stick/backup/src/A
  check "also in a directory" test -f stick/backup/src/Old/f
  check "under the new name" test "$(find stick/backup/src -maxdepth 1 -iname a -printf %f)" = A
  check "and the next one" exits 0 "${backup[@]}"
  check "does nothing" test "$(grep -c '^deleting' "$WORK/.log")" = 0
  mv src/A src/a && mv src/Old src/old
  touch src/twin src/Twin
  echo Twin > src/Twin
  case $type in
    vfat | exfat)
      check "two names that it takes for one" exits 1 "${backup[@]}"
      check "are said" says "one of them is lost"
      check "unless one is left out" exits 0 "${backup[@]}" --exclude Twin
      ;;
    *) check "two names that differ in case" exits 0 "${backup[@]}" ;;
  esac
  rm src/twin src/Twin
  # FAT drops the dot
  echo d > src/dot.
  check "a dot at the end" exits 0 "${backup[@]}"
  check "again" exits 0 "${backup[@]}"
  check "is there" cmp src/dot. stick/backup/src/dot.
  rm src/dot.
  # What cannot be read, and is there under another case
  echo solo > src/solo
  check "a file" exits 0 "${backup[@]}"
  mv src/solo src/Solo && chmod 0 src/Solo
  check "that cannot be read, and has another name" exits 1 "${backup[@]}"
  check "is not lost" test -n "$(find stick/backup/src -iname solo -type f -printf x)"
  rm src/Solo
  check "until it is gone" exits 0 "${backup[@]}"
  check "with what was kept" test -z "$(find stick/backup/src -iname solo -o -name '.rsync-backup*')"
}
# shellcheck disable=SC2329  # check calls it
links() { test stick/backup/src/a -ef stick/backup/src/hard -a "$(readlink stick/backup/src/soft)" = a; }

on vfat "uid=$me" mkfs.vfat
check "has no links" test ! -e stick/backup/src/soft
check "a name that differs in case" mkdir -p x/SRC
echo x > x/SRC/x
check "is the same backup" exits 1 rsync-backup -t stick/backup x/SRC src
check "which is refused" says "it ignores case"
umount stick
on exfat "uid=$me" mkfs.exfat
check "has no links" test ! -e stick/backup/src/soft
umount stick
on ntfs3 "uid=$me" mkntfs -q -F
check "has the links" links
umount stick
on ntfs-3g "uid=$me" mkntfs -q -F
check "has the links" links
umount stick
on ext4 defaults mke2fs -q -F
check "has the links" links
check "has the modes" test "$(stat -c %a stick/backup/src/old)" = 750
umount stick

# The same directory by way of another mount of the disk, and a subvolume in a source
wipe
mkfs.btrfs -q -f "$disk"
udevadm trigger --settle "$disk"
mount -t btrfs "$disk" stick
btrfs -q subvolume create stick/home
btrfs -q subvolume create stick/home/sub
mkdir stick/home/me stick/backup home2 && echo s > stick/home/sub/s && echo m > stick/home/me/m
mount -t btrfs -o subvol=home "$disk" home2
HOME=$WORK/home2/me check "what holds the home directory, by another mount" exits 2 rsync-backup --prune -t stick src
check "is refused" says "home directory"
check "has it still" test -f home2/me/m
check "a source in the target, by another mount" exits 2 rsync-backup -t stick/home home2/me
check "a subvolume" exits 0 rsync-backup -t stick/backup home2
check "is copied" test -f stick/backup/home2/sub/s
umount home2 stick

finish
