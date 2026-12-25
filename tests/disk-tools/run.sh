#!/usr/bin/env bash
# flash and persist, on /dev/vdb and /dev/vdc, which it overwrites: only ever as root in the virtual
# machine of nix/vm-tests.nix.
# shellcheck disable=SC2016,SC2329,SC2034  # check evaluates its condition: it is quoted, and shellcheck does not see what it uses
set -euo pipefail
W=$(mktemp -d)
fails=0 rc=0

await() { timeout 60 sh -c 'until grep -q "$1" "$2"; do sleep 0.2; done' - "$1" "$W/out"; }
# run ANSWERS COMMAND...: on a terminal where ANSWERS are typed. AT_PROMPT is run
# once the output shows WAIT_FOR, before anything is typed; DURING likewise, after.
run() {
  local answers=$1 cmd
  shift
  : > "$W/out"
  printf -v cmd '%q ' "$@"
  [ -z "${PIPED:-}" ] || cmd="echo $PIPED | $cmd"
  rc=0
  # shellcheck disable=SC2094  # the prompt is awaited in the output on purpose
  {
    if [ -n "${AT_PROMPT:-}" ]; then
      await "Type 'yes'"
      eval "$AT_PROMPT"
    fi
    printf %b "$answers"
    if [ -n "${DURING:-}" ]; then
      await "$WAIT_FOR"
      eval "$DURING"
    fi
  } | timeout 300 script -qefc "$cmd" /dev/null > "$W/out" 2>&1 || rc=${PIPESTATUS[1]} # the tool's, not the typing's
}
check() { # label  shell condition
  if eval "$2"; then
    echo "  ok    $1"
  else
    echo "  FAIL  $1   (rc=$rc)"
    tail -n 25 "$W/out" | sed 's/^/        > /'
    fails=$((fails + 1))
  fi
}
says() { grep -qF -- "$1" "$W/out"; }
sum() { sha256sum < "$1"; }
# The disk still holds what `before` read, and the tool failed saying $1.
before() { sync && was=$(sum "$1"); }
same() { sync && [ "$(sum "$1")" = "$was" ]; }
refused() { [ "$rc" != 0 ] && says "$1"; }
# mount takes a disk's type from udev's database, which holds the last one until udev has read the
# disk again: so after each new file system, and before a mount.
probed() { udevadm trigger --settle "$@"; }
# A stick: one partition with a file on it, and a second, empty.
stick() {
  wipefs -qaf "$1"
  printf 'label: dos\n,100M,L\n,20M,L\n' | sfdisk -q --wipe always "$1"
  udevadm settle
  mke2fs -q -F -t ext4 "$1"1
  probed "$1"1
}

flash_() {
  echo "flash"
  local img=$W/image.iso d=/dev/vdb
  head -c 20M /dev/urandom > "$img"
  printf '\0' | dd of="$img" bs=1 seek=1000000 conv=notrunc status=none # not the x written over it below

  stick $d
  mkdir -p /run/media/u/stick && mount ${d}1 /run/media/u/stick
  run 'yes\n' flash -i "$img" -d $d
  check "a stick mounted by the desktop -> unmounted, written, verified" \
    '[ $rc = 0 ] && says "Verification passed" && says "safely remove" && cmp -n 20971520 "$W/image.iso" /dev/vdb && ! findmnt /run/media/u/stick >/dev/null'
  # The backup GPT at the end is not part of a hybrid image, so it must not stay.
  printf 'label: gpt\n,,L\n' | sfdisk -q --wipe always $d
  run 'yes\n' flash -i "$img" -d $d
  check "no signature of an old GPT is left at the end" '[ $rc = 0 ] && ! tail -c 512 /dev/vdb | grep -q "EFI PART"'

  WAIT_FOR="cool and finalize" DURING="printf x | dd of=$d bs=1 seek=1000000 conv=fsync status=none" \
    run 'yes\n' flash -i "$img" -d $d
  check "one byte differs afterwards -> verification fails" 'refused "Verification failed" && ! says SUCCESS'

  stick $d
  before $d
  run 'no\n' flash -i "$img" -d $d
  check "the answer is no -> nothing is written" 'says "aborted by user" && same '$d
  PIPED=yes run 'no\n' flash -i "$img" -d $d
  check "a pipe cannot answer" 'says "aborted by user" && same '$d
  rc=0
  setsid -w flash -i "$img" -d $d < /dev/null > "$W/out" 2>&1 || rc=$?
  check "no terminal -> refused, and says so" 'refused "No controlling terminal" && same '$d

  run 'yes\n' flash -i "$img" -d ${d}1
  check "a partition -> refused" 'refused "not a raw disk" && same '$d
  mkdir -p /srv/data && mount ${d}1 /srv/data
  before $d
  run 'yes\n' flash -i "$img" -d $d
  check "a disk mounted elsewhere -> refused" 'refused "mounted at" && same '$d
  cp "$img" /srv/data/image.iso
  before $d
  run 'yes\n' flash -i /srv/data/image.iso -d $d
  check "the image is on the target -> refused" 'refused "resides within the block stack" && same '$d
  umount /srv/data
  before $d
  AT_PROMPT="mount ${d}1 /srv/data" run 'yes\n' flash -i "$img" -d $d
  umount /srv/data || true # a tool that went on has done it
  check "mounted while it asks -> refused" 'refused "Refusing to auto-unmount" && ! cmp -s -n 1048576 "$W/image.iso" '$d
  cp "$img" "$W/growing.iso"
  before $d
  AT_PROMPT="printf more >> $W/growing.iso" run 'yes\n' flash -i "$W/growing.iso" -d $d
  check "the image grows while it asks -> refused" 'refused "changed while the question waited" && same '$d
  cp "$img" "$W/growing.iso"
  WAIT_FOR="Deleting residual" DURING="sleep 2; printf more >> $W/growing.iso" \
    run 'yes\n' flash -i "$W/growing.iso" -d $d --throttle 4M
  check "or while it is written -> no success" 'refused "changed while it was written" && ! says SUCCESS'
  stick $d
  mkswap -q ${d}2 && swapon ${d}2
  before $d
  run 'yes\n' flash -i "$img" -d $d
  check "swap in use -> refused" 'refused "ACTIVE SWAP" && same '$d
  swapoff ${d}2
  echo "0 2048 linear ${d}2 0" | dmsetup create over
  run 'yes\n' flash -i "$img" -d $d
  check "device-mapper on top -> refused" 'refused "stacked block volume" && same '$d
  dmsetup remove over
  truncate -s 300M "$W/big.iso"
  run 'yes\n' flash -i "$W/big.iso" -d $d
  check "an image larger than the disk -> refused" 'refused "exceeds the target" && same '$d
  gzip -k "$img"
  run 'yes\n' flash -i "$img.gz" -d $d
  check "a compressed image -> refused" 'refused "compressed" && same '$d
  blockdev --setro $d
  run 'yes\n' flash -i "$img" -d $d
  check "a write-protected disk -> refused" 'refused "write-protected" && same '$d
  blockdev --setrw $d
}

persist_() {
  echo "persist"
  local d=/dev/vdc
  # The image's partition, with room after it.
  image() {
    wipefs -qaf $d
    printf 'label: dos\n,100M,L\n' | sfdisk -q --wipe always $d
    udevadm settle
    mke2fs -q -F -t ext4 ${d}1
    probed ${d}1
    mkdir -p /srv/data /srv/new
  }
  image
  before ${d}1
  run 'yes\n' persist --dev $d
  check "a second partition, labelled and configured" \
    '[ $rc = 0 ] && [ "$(blkid -s LABEL -o value '${d}2')" = persistence ] && mount '${d}2' /srv/new && [ "$(cat /srv/new/persistence.conf)" = "/ union" ]'
  umount /srv/new
  check "the image's partition is unchanged" "same ${d}1"
  before $d
  run 'yes\n' persist --dev $d
  check "no room left -> fails, and changes nothing" "[ \$rc != 0 ] && same $d"

  image
  before $d
  run 'no\n' persist --dev $d
  check "the answer is no -> nothing is written" "says 'aborted by user' && same $d"
  rc=0
  setsid -w persist --dev $d < /dev/null > "$W/out" 2>&1 || rc=$?
  check "no terminal -> refused, and says so" "refused 'No controlling terminal' && same $d"
  run 'yes\n' persist --dev ${d}1
  check "a partition -> refused" "refused 'not a raw disk' && same $d"
  mount ${d}1 /srv/data
  before $d
  run 'yes\n' persist --dev $d
  check "a disk mounted elsewhere -> refused" "refused 'mounted at' && same $d"
  umount /srv/data
  AT_PROMPT="mount ${d}1 /srv/data" run 'yes\n' persist --dev $d
  umount /srv/data || true # a tool that went on has done it
  check "mounted while it asks -> refused" "refused 'Refusing to auto-unmount' && [ ! -e ${d}2 ]"

  # A btrfs of two disks: findmnt names the first alone.
  image
  wipefs -qaf /dev/vdb
  mkfs.btrfs -q -f /dev/vdb ${d}1
  probed /dev/vdb ${d}1
  mount /dev/vdb /srv/data
  before $d
  run 'yes\n' persist --dev $d
  check "in use by a btrfs of several disks -> refused" "refused 'as busy' && [ ! -e ${d}2 ] && same $d"
  umount /srv/data
}

flash_
persist_
[ "$fails" = 0 ] || {
  echo "disk-tools: $fails failed"
  exit 1
}
echo "disk-tools: all passed"
