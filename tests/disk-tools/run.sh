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
refused() { [ "$rc" = 1 ] && says "$1"; }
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
  local d=/dev/vdc system root label option dir
  # image NAME...: an ISO with these at its root, as $W/live.iso. NAME=TEXT is a file; others are directories.
  image() {
    local name
    dir=$(mktemp -d "$W/iso.XXXX")
    head -c 8M /dev/urandom > "$dir/data"
    for name; do
      case $name in
        *=*) mkdir -p "$(dirname "$dir/${name%%=*}")" && printf %s "${name#*=}" > "$dir/${name%%=*}" ;;
        *) mkdir -p "$dir/$name" ;;
      esac
    done
    pack
  }
  # pack: that image again, once something was changed in $dir.
  pack() {
    rm -f "$W/live.iso"
    xorriso -as mkisofs -quiet -R -V LIVE -o "$W/live.iso" "$dir" 2> /dev/null
  }
  # write [TABLE]: that image, with a table as real ones have it, is what the disk holds.
  write() {
    local size
    size=$(($(stat -c %s "$W/live.iso") / 512))
    case ${1:-dos} in
      dos | dos-at-0) printf 'label: dos\nstart=64,size=%s,type=0,bootable\n' $((size - 64)) ;;
      gpt)
        truncate -s +1M "$W/live.iso"
        printf 'label: gpt\nfirst-lba: 64\nstart=64,size=%s\n' $((size - 64))
        ;;
      short) printf 'label: dos\nstart=64,size=4096\n' ;;
      four) printf 'label: dos\nstart=64,size=100\nstart=164,size=100\nstart=264,size=100\nstart=364,size=100\n' ;;
      none) ;;
    esac > "$W/table"
    [ ! -s "$W/table" ] || sfdisk -q --no-tell-kernel --wipe never "$W/live.iso" < "$W/table"
    # The second entry of the MBR: one inside the first partition, which sfdisk would not make, and Ubuntu's,
    # empty but active
    case ${1:-dos} in
      dos) printf '\0\0\0\0\xef\0\0\0\x50\0\0\0\x64\0\0\0' ;;
      gpt) printf '\x80\0\1\0\0\0\1\0\0\0\0\0\1\0\0\0' ;;
    esac | dd of="$W/live.iso" bs=1 seek=462 conv=notrunc status=none
    [ "${1:-}" != dos-at-0 ] || printf '\0' | dd of="$W/live.iso" bs=1 seek=454 conv=notrunc status=none # NixOS's
    wipefs -qaf $d
    dd if=/dev/zero of=$d bs=1M count=64 conv=fsync status=none
    dd if="$W/live.iso" of=$d bs=1M conv=fsync status=none
    flock $d blockdev --rereadpt $d # it fails while udev, which takes this lock, reads a partition
    probed $d
  }
  new() { lsblk -nrpo NAME $d | tail -n 1; }
  # The image but for the tables, at its start and its end, is on the disk.
  kept() { cmp -i 32768 -n $(($(isosize "$W/live.iso") - 32768)) "$W/live.iso" "$d"; }
  untouched() { refused "$1" && same "$d"; }
  mkdir -p /srv/data /srv/new

  while read -r system root label option; do
    image "$root" EFI/BOOT/grub.cfg='linux rd.live.image rd.live.check' # where AlmaLinux 9 has it
    write
    run 'yes\n' persist -d $d
    check "$system: a partition with its label, and its option is told" \
      '[ $rc = 0 ] && kept && [ "$(blkid -p -s LABEL -o value "$(new)")" = $label ] && says "  $option"'
    check "$system: sound, and without what Debian 11 cannot check" 'e2fsck -fn "$(new)" && ! dumpe2fs -h "$(new)" | grep orphan_file'
    check "$system: the partition is as long as its file system" \
      '[ "$(blockdev --getsize64 "$(new)")" = "$(dumpe2fs -h "$(new)" 2> /dev/null | awk "/^Block count/ { n = \$3 } /^Block size/ { print n * \$3 }")" ]'
    if [ "$root" = LiveOS ]; then
      check "$system: an overlay with the SELinux context of /" \
        '[ "$(for i in overlay ovlwork; do debugfs -R "ea_get /$i security.selinux" "$(new)" 2> /dev/null; done | grep -c "\"system_u:object_r:root_t:s0\"")" = 2 ]'
      check "$system: that its menu's test fails is told" 'says "will fail from then on" && says "tests the medium"'
    else
      check "$system: no word of a test of the medium" '! says "tests the medium"'
    fi
    mount "$(new)" /srv/new
    case $root in
      live) check "$system: persistence.conf" '[ "$(cat /srv/new/persistence.conf)" = "/ union" ]' ;;
      LiveOS) check "$system: the directories of an overlay" '[ -d /srv/new/overlay ] && [ -d /srv/new/ovlwork ]' ;;
      nix-store*) check "$system: a home that is its user's" '[ "$(stat -c "%a %u %g" /srv/new/nixos)" = "700 1000 100" ]' ;;
    esac
    check "$system: everyone can enter" '[ "$(stat -c "%a %u" /srv/new)" = "755 0" ]'
    umount /srv/new
  done << 'EOF'
Debian live persistence persistence
Ubuntu casper writable persistent
Arch arch persistence cow_label=persistence
Fedora LiveOS live-overlay rd.live.overlay=LABEL=live-overlay:/overlay
NixOS nix-store.squashfs= live-home systemd.mount-extra=LABEL=live-home:/home:ext4
EOF

  image live
  write
  run 'yes\n' persist --dev=$d
  before $d
  run 'yes\n' persist -d $d
  check "a second run -> makes none, and tells the option again" '[ $rc = 0 ] && says "already" && says "  persistence" && same '$d
  write dos-at-0
  run 'yes\n' persist -d $d
  check "an image whose partition starts at 0" '[ $rc = 0 ] && kept && [ "$(blkid -p -s LABEL -o value ${d}2)" = persistence ]'
  write short
  run 'yes\n' persist -d $d
  check "an image longer than its partition -> nothing of it is overwritten" '[ $rc = 0 ] && kept'
  write
  printf 'start=%s,size=6M,type=5\nstart=%s,size=1M\nstart=%s,size=1M\n' $((60 * 2048)) $((61 * 2048)) $((63 * 2048)) |
    sfdisk -q --append --wipe never $d
  udevadm settle
  run 'yes\n' persist -d $d
  check "three partitions, and two in the last -> a fourth, after them" \
    '[ $rc = 0 ] && [ "$(lsblk -nro START ${d}4)" = $((66 * 2048)) ]'
  write gpt
  run 'yes\n' persist -d $d
  check "a GPT, whose copy is not at the end of the disk" \
    '[ $rc = 0 ] && kept && [ "$(blkid -p -s LABEL -o value ${d}2)" = persistence ] && sfdisk --verify $d'
  check "the active entry in its protective MBR stays" 'cmp -i 462 -n 48 "$W/live.iso" '$d
  write
  LOCK_BLOCK_DEVICE=1 run 'yes\n' timeout -k 5 60 persist -d $d
  check "sfdisk is told by the environment to lock the disk -> does not wait for our lock" '[ $rc = 0 ]'

  write
  before $d
  run 'no\n' persist -d $d
  check "the answer is no -> nothing is written" '[ $rc = 0 ] && says "Nothing was changed" && same '$d
  PIPED=yes run 'no\n' persist -d $d
  check "a pipe cannot answer" 'says "Nothing was changed" && same '$d
  rc=0
  setsid -w persist -d $d < /dev/null > "$W/out" 2>&1 || rc=$?
  check "no terminal -> refused, and says so" 'untouched "no terminal"'
  run 'yes\n' persist -d ${d}1
  check "a partition -> refused" 'untouched "not a whole disk"'
  blockdev --setro $d
  run 'yes\n' persist -d $d
  blockdev --setrw $d
  check "write-protected -> refused" 'untouched "write-protected"'
  for wrong in "" "-d" "-d -h" "--dev=" "-d $d more" "--device $d"; do
    # shellcheck disable=SC2086  # words
    run '' persist $wrong
    check "a mistake: persist $wrong -> 2" '[ $rc = 2 ] && says "--help"'
  done

  run '' persist -d "$W"
  check "not a disk -> refused" 'refused "is not a disk"'
  run '' persist --help
  check "the help" '[ $rc = 0 ] && says "Usage: persist"'

  printf 'start=%s,size=40M\n' $((100 * 2048)) | sfdisk -q --append --wipe never $d
  udevadm settle
  mke2fs -q -F -t ext4 ${d}3
  probed ${d}3
  before ${d}3
  run 'yes\n' persist -d $d
  check "a partition after a gap -> the new one is after it, not in the gap" \
    '[ $rc = 0 ] && same ${d}3 && [ "$(lsblk -nro START ${d}4)" = $((140 * 2048)) ]'
  write
  printf 'start=%s,size=120M\n' $((30 * 2048)) | sfdisk -q --append --wipe never $d
  udevadm settle
  mount_at() { mke2fs -q -F -t ext4 -E lazy_itable_init=0,lazy_journal_init=0 ${d}3 && probed ${d}3 && mount ${d}3 "$1"; }
  mkdir -p /run/media/u/a\ stick
  mount_at /run/media/u/a\ stick
  run 'yes\n' persist -d $d
  check "mounted by the desktop, at a name with a blank -> unmounted, and made" '[ $rc = 0 ] && ! findmnt ${d}3 && [ -b ${d}4 ]'
  write
  printf 'start=%s,size=120M\n' $((30 * 2048)) | sfdisk -q --append --wipe never $d
  udevadm settle
  mount_at /srv/data
  before $d
  run 'yes\n' persist -d $d
  check "mounted elsewhere -> refused" 'untouched "mounted at"'
  umount /srv/data
  before $d
  AT_PROMPT="mount -r ${d}3 /srv/data" run 'yes\n' persist -d $d
  umount /srv/data || true # a tool that went on has done it
  check "mounted while it asks -> refused" 'untouched "mounted at"'
  mkswap -q ${d}3 && swapon ${d}3
  before $d
  run 'yes\n' persist -d $d
  check "swap in use -> refused" 'untouched "in use as swap" && swapon --show=NAME --noheadings | grep -q ${d}3'
  swapoff ${d}3 || true
  echo "0 2048 linear ${d}3 0" | dmsetup create over
  run 'yes\n' persist -d $d
  check "device-mapper on top -> refused" 'untouched "close that first"'
  dmsetup remove over
  # A btrfs of two disks: findmnt names the first alone.
  wipefs -qaf /dev/vdb
  mkfs.btrfs -q -f /dev/vdb ${d}3
  probed /dev/vdb ${d}3
  mount /dev/vdb /srv/data
  before $d
  run 'yes\n' persist -d $d
  check "in use by a btrfs of several disks -> refused" 'untouched "in use by something"'
  umount /srv/data

  write
  printf 'start=%s,size=170M\n' $((30 * 2048)) | sfdisk -q --append --wipe never $d
  before $d
  run 'yes\n' persist -d $d
  check "little room -> refused" 'untouched "64 MiB free"'
  write four
  before $d
  run 'yes\n' persist -d $d
  check "four partitions -> refused" 'untouched "four partitions"'
  image live
  write none
  before $d
  run 'yes\n' persist -d $d
  check "no partition table -> refused" 'untouched "no partition table"'
  image install
  write
  before $d
  run 'yes\n' persist -d $d
  check "an ISO of no live system -> refused" 'untouched "no live system"'
  image LiveOS boot/grub2/grub.cfg="linux rd.live.image rd.live.overlay.persistent"
  write
  before $d
  run 'yes\n' persist -d $d
  check "openSUSE -> makes its own, so refused" 'untouched "makes its own partition"'
  image live casper boot/grub/grub.cfg='linux /casper/vmlinuz boot=casper'
  write
  run 'no\n' persist -d $d
  check "Mint 21.3, which has /live and /casper -> as Ubuntu" '[ $rc = 0 ] && says "Ubuntu or one derived"'
  image live casper boot/grub/grub.cfg='linux /live/vmlinuz boot=live live-media-path=/casper'
  write
  run 'no\n' persist -d $d
  check "LMDE 6, which has them too -> as Debian" '[ $rc = 0 ] && says "Debian or one derived"'
  image live casper
  write
  before $d
  run 'yes\n' persist -d $d
  check "both, and no menu -> refused" 'untouched "cannot read the menu"'
  for menu in 'linux /vmlinuz' $'linux boot=live\nlinux boot=casper'; do
    image live casper boot/grub/grub.cfg="$menu"
    write
    before $d
    run 'yes\n' persist -d $d
    check "both, and a menu that does not tell -> refused" 'untouched "no live system"'
  done
  image LiveOS boot/grub2/grub.cfg='linux rd.live.image'
  write
  run 'no\n' persist -d $d
  check "Bazzite, whose menu has no test of the medium -> no word of one" '[ $rc = 0 ] && says "Fedora or one derived" && ! says "test of the medium"'
  image LiveOS boot/grub2/grub.cfg='linux root=install:CDLABEL=Install'
  write
  before $d
  run 'yes\n' persist -d $d
  check "the installer of Leap 16, laid out as Fedora -> refused" 'untouched "no live system"'
  image LiveOS
  write
  before $d
  run 'yes\n' persist -d $d
  check "its menu cannot be read -> refused" 'untouched "cannot read the menu"'
  # A stick can be anyone's. This menu is a directory with a link out of it, then, after a file that
  # cannot be read, the second menu is one with a file that goes through the link.
  image LiveOS boot/grub2/grub.cfg/file=x EFI/BOOT/grub.cfg/x/planted=x
  ln -s /srv/data "$dir/boot/grub2/grub.cfg/x"
  head -c 12345 /dev/zero > "$dir/boot/grub2/grub.cfg/file"
  pack
  # Its record has the block, then the size, in both byte orders: the block becomes one past the disk.
  local at
  at=$(LC_ALL=C grep -obUaP '\x39\x30\x00\x00\x00\x00\x30\x39' "$W/live.iso" | cut -d : -f 1)
  printf '\xf0\xff\xff\x07\x07\xff\xff\xf0' |
    dd of="$W/live.iso" bs=1 seek=$((at - 8)) conv=notrunc status=none
  write
  run 'no\n' persist -d $d
  check "a menu made to write elsewhere -> refused, and writes nothing" 'refused "cannot read the menu" && [ ! -e /srv/data/planted ]'
  image LiveOS boot/grub2/grub.cfg='linux rd.live.image'
  head -c 2M /dev/zero >> "$dir/boot/grub2/grub.cfg"
  pack
  write
  before $d
  run 'yes\n' persist -d $d
  check "a menu without end -> refused" 'untouched "cannot read the menu"'
  wipefs -qaf $d
  printf 'label: dos\n,100M,L\n' | sfdisk -q $d
  before $d
  run 'yes\n' persist -d $d
  check "no ISO -> refused" 'untouched "no ISO image"'

  # Its programs are named by its PATH, so a stub goes before them in a copy.
  image live
  write
  stub() {
    mkdir -p "$W/stub"
    printf '#!%s\n%s\n' "$BASH" "$2" > "$W/stub/$1"
    chmod +x "$W/stub/$1"
    sed "s|^export PATH=.*|&; PATH=$W/stub:\$PATH|" "$(command -v persist)" > "$W/persist"
    chmod +x "$W/persist"
  }
  table_same() { sfdisk --dump "$d" > "$W/after" && cmp "$W/before" "$W/after" && [ ! -e "${d}3" ]; }
  sfdisk --dump $d > "$W/before"
  stub mkfs.ext4 'exit 1'
  run 'yes\n' "$W/persist" -d $d
  check "it cannot format -> no partition" 'refused "cannot format" && table_same'
  stub mkfs.ext4 'echo formatting; exec sleep 30'
  local signal
  for signal in INT TERM HUP; do
    WAIT_FOR=formatting DURING="pkill -$signal -f '^[^ ]*bash $W/persist'; pkill -$signal -f 'sleep 30'" run 'yes\n' "$W/persist" -d $d
    check "$signal while it formats -> no partition, and nothing left in /tmp" \
      '[ $rc = $((128 + $(kill -l $signal))) ] && table_same && ! ls -d /tmp/persist.*'
  done
  rm "$W/stub/mkfs.ext4"
  stub sfdisk '[[ " $* " != *" --append "* ]] || { echo no such luck; exit 1; }; exec '"$(command -v sfdisk)"' "$@"'
  run 'yes\n' "$W/persist" -d $d
  check "it cannot add the partition -> says so, and why" 'refused "adding the partition" && says "no such luck" && table_same'

  local loop
  image live
  write
  truncate -s 200M "$W/live.iso"
  loop=$(losetup -f --show "$W/live.iso")
  run 'yes\n' persist -d "$loop"
  check "a loop device whose partitions the system does not show" \
    '[ $rc = 0 ] && sfdisk --dump "$loop" | grep -q "${loop}p3"'
  losetup -d "$loop"
}

flash_
persist_
[ "$fails" = 0 ] || {
  echo "disk-tools: $fails failed"
  exit 1
}
echo "disk-tools: all passed"
