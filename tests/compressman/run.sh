#!/usr/bin/env bash
# Mock test-suite for compressman. Usage: tests/compressman/run.sh [test-name ...]
# COMPRESSMAN=<binary> runs the suite against a built compressman; unset, as in
# the Nix check (nix/suites.nix says why), it runs against
# tools/compressman.sh in the repository. Sandboxes are created under TMPDIR,
# never a hardcoded /tmp.
#
# THE TEMPLATE IS ABSOLUTE, and it has to be. It was a bare
# `mktemp -d chdtest.XXXXXX`, which creates RELATIVE TO $PWD -- and ok() ends
# every passing test with `cd /`, so from the second test onward the sandbox
# was created in the ROOT DIRECTORY. Run as root that silently works and
# litters / with chdtest.* directories; run as an unprivileged user, which is
# what the Nix builder is, it is "mktemp: failed to create directory ...
# Permission denied" and the suite collapses. It made the header's own claim
# above false, and it is why `nix build .#checks.<s>.compressman-tests` had
# never succeeded while the suite "passed" locally.

# SHELLCHECK, FILE-SCOPED, WITH REASONS; these sixteen findings are false:
#   SC2016  fourteen `printf '...$1...'` writing SHIM SCRIPTS. The single
#           quotes are the point: $1 must reach the shim as a literal, not be
#           expanded by the script that writes it. Double quotes would break
#           every shim.
#   SC2012  two `ls -- *.chd | wc -l` COUNTING files this test just created,
#           in a directory it owns, with names it chose. `find` would say the
#           same thing less legibly.
# File-scoped rather than sixteen inline directives, which would bury the test
# logic; the trade is that a genuine future instance of either would be hidden,
# so prefer an inline directive if a new one appears for a different reason.
# shellcheck disable=SC2016,SC2012
set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# SHIMS MUST NOT HARDCODE PATHS. Every fake tool below used
# a hardcoded /bin/bash and delegated to absolute paths under /usr/bin or
# /usr/local/bin for chdman, df, find and dolphin-tool. A Nix builder has no
# /usr at all, and the dolphin one is not a real path on any NixOS machine --
# so a shim either failed to start or fell through to nothing, and which tests
# noticed depended only on whether their early-return branch happened to match
# the probe the script made. Resolved HERE, before any shim directory is
# prepended to PATH, so `command -v` still sees the real tools.
# The interpreter goes in as a printf ARGUMENT rather than inside the format
# (SC2059): a `%` in a store path would otherwise be read as a conversion.
SHIM_BASH=$(command -v bash)
REAL_CHDMAN=$(command -v chdman || true)
REAL_DF=$(command -v df || true)
REAL_FIND=$(command -v find || true)
REAL_DOLPHIN=$(command -v dolphin-tool || true)
# THE 7-ZIP BINARY IS NOT ALWAYS CALLED 7z. compressman accepts 7zz, 7z or 7za
# (its 7-Zip lookup), and nixpkgs' _7zz package ships ONLY `7zz` -- so the
# fixture-building calls below, which hardcoded `7z`, silently produced no
# archive in a Nix builder and three arc_* tests failed on the missing file
# rather than on anything they meant to check.
SEVENZ=$(command -v 7zz || command -v 7z || command -v 7za || true)
export REAL_CHDMAN REAL_DF REAL_FIND REAL_DOLPHIN

SCRIPT=$HERE/ps2.sh
MK="python3 $HERE/mkimg.py"
MKW="python3 $HERE/mkwii.py"
MKR="python3 $HERE/mkrar.py"
MKROM="python3 $HERE/mkrom.py"
COMPRESSMAN_RAW="${COMPRESSMAN:-$HERE/../../tools/compressman.sh}" # the file itself, for tests that wrap it
GB=$HERE/gb.sh
WII=$HERE/wii.sh
GC=$HERE/gc.sh
PS1=$HERE/ps1.sh
SAT=$HERE/saturn.sh
DC=$HERE/dreamcast.sh
run_sat() {
  "$SAT" "$@" > out.txt 2>&1
  RC=$?
}
run_dc() {
  "$DC" "$@" > out.txt 2>&1
  RC=$?
}
chd_pad() { chdman info -v -i "$1" 2> /dev/null | grep -o 'PAD:[0-9]*' | sort -t: -k2,2n | tail -n1 || :; }
chd_frames() { chdman info -v -i "$1" 2> /dev/null | awk '/TRACK:/{for(i=1;i<=NF;i++){if($i~/^FRAMES:/){split($i,a,":");f+=a[2]} if($i~/^PAD:/){split($i,a,":");f-=a[2]}}} END{print f}'; }
mk_sat_set() { # $1 stem: Saturn-style MODE1/2352 data + audio with system id
  $MK cd "$1 (Track 1).bin" 300 1 "SEGA SEGASATURN "
  head -c $((2352 * 120)) /dev/urandom > "$1 (Track 2).bin"
  printf 'FILE "%s (Track 1).bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\nFILE "%s (Track 2).bin" BINARY\n  TRACK 02 AUDIO\n    INDEX 00 00:00:00\n    INDEX 01 00:02:00\n' "$1" "$1" > "$1.cue"
}
mk_gdi() { # $1 stem: GD-ROM layout, high-density data track carries the Dreamcast id
  $MK cd "$1 (Track 1).bin" 300 1
  head -c $((2352 * 200)) /dev/urandom > "$1 (Track 2).raw"
  $MK cd "$1 (Track 3).bin" 400 1 "SEGA SEGAKATANA "
  printf '3\n1 0 4 2352 "%s (Track 1).bin" 0\n2 300 0 2352 "%s (Track 2).raw" 0\n3 45000 4 2352 "%s (Track 3).bin" 0\n' "$1" "$1" "$1" > "$1.gdi"
}
mk_dc_redump() { # $1 stem: Redump-style Dreamcast cue with area markers
  $MK cd "$1 (Track 1).bin" 300 1
  head -c $((2352 * 200)) /dev/urandom > "$1 (Track 2).bin"
  $MK cd "$1 (Track 3).bin" 400 1 "SEGA SEGAKATANA "
  printf 'REM SINGLE-DENSITY AREA\nFILE "%s (Track 1).bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\nFILE "%s (Track 2).bin" BINARY\n  TRACK 02 AUDIO\n    INDEX 00 00:00:00\n    INDEX 01 00:02:00\nREM HIGH-DENSITY AREA\nFILE "%s (Track 3).bin" BINARY\n  TRACK 03 MODE1/2352\n    INDEX 01 00:00:00\n' "$1" "$1" "$1" > "$1.cue"
}
run_ps1() {
  "$PS1" "$@" > out.txt 2>&1
  RC=$?
}
run_gb() {
  "$GB" "$@" > out.txt 2>&1
  RC=$?
}
run_con() {
  "$HERE/$1.sh" "${@:2}" > out.txt 2>&1
  RC=$?
}              # $1 console: any console stub
mk_ps1_set() { # $1 stem: Redump-style data + audio tracks with a cue
  $MK cd "$1 (Track 1).bin" 300 2
  head -c $((2352 * 120)) /dev/urandom > "$1 (Track 2).bin"
  printf 'FILE "%s (Track 1).bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\nFILE "%s (Track 2).bin" BINARY\n  TRACK 02 AUDIO\n    INDEX 00 00:00:00\n    INDEX 01 00:02:00\n' "$1" "$1" > "$1.cue"
}
run_gc() {
  "$GC" "$@" > out.txt 2>&1
  RC=$?
}
run_wii() {
  "$WII" "$@" > out.txt 2>&1
  RC=$?
}
rvz_ok() {
  local h
  h=$(dolphin-tool header -i "$1" 2> /dev/null)
  [[ $h == *"Compression Method: Zstandard"* ]]
}
export CHD_NP=2
PASS=0
FAIL=0
CUR=''

OPEN=''
t() {
  [[ -z $OPEN ]] || {
    FAIL=$((FAIL + 1))
    printf '  FAIL %s: test ended without a verdict (a bare command failed mid-chain)\n' "$OPEN"
  }
  CUR=$1
  OPEN=$1
  SB=$(mktemp -d "${TMPDIR:-/tmp}/chdtest.XXXXXX")
  cd "$SB" || exit 1
}
ok() {
  PASS=$((PASS + 1))
  OPEN=''
  printf '  PASS %s\n' "$CUR"
  cd /
  rm -rf -- "${SB:?}"
}
fail() {
  FAIL=$((FAIL + 1))
  OPEN=''
  printf '  FAIL %s: %s\n' "$CUR" "$*"
  printf '    --- output ---\n'
  sed 's/^/    /' "$SB/out.txt" 2> /dev/null | tail -n 25
  cd /
}
assert() {
  "$@" || {
    fail "assert failed: $*"
    return 1
  }
  return 0
}
run_script() {
  "$SCRIPT" "$@" > out.txt 2>&1
  RC=$?
}
has_output() { grep -qF -- "$1" out.txt; }
no_output() { ! grep -qF -- "$1" out.txt; } # `assert ! cmd` would run a command named "!"
chd_kind() {
  local i
  i=$(chdman info -v -i "$1" 2> /dev/null)
  [[ $i == *"Tag='DVD '"* ]] && echo dvd || echo cd
}
chd_track() {
  local i
  i=$(chdman info -v -i "$1" 2> /dev/null)
  i=$(printf '%s\n' "$i" | grep -o 'TYPE:[A-Z0-9_]*')
  printf '%s\n' "$i" | head -n1
}
no_leftovers() { [[ ! -e .compressman-work ]] && ! ls -- *.part > /dev/null 2>&1 && [[ ! -s .compressman.lock ]]; }

want=("$@")
sel() { ((${#want[@]} == 0)) || [[ " ${want[*]} " == *" $1 "* ]]; }

# ---------------------------------------------------------------------------
sel zip_dvd && {
  t zip_dvd
  $MK dvd "Baldur's Gate - Dark Alliance (USA).iso" 1000
  zip -q "Baldur's Gate - Dark Alliance (USA).zip" "Baldur's Gate - Dark Alliance (USA).iso" && rm "Baldur's Gate - Dark Alliance (USA).iso"
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Baldur's Gate - Dark Alliance (USA).chd" ] &&
    assert [ ! -e "Baldur's Gate - Dark Alliance (USA).zip" ] &&
    assert [ "$(chd_kind "Baldur's Gate - Dark Alliance (USA).chd")" = dvd ] &&
    assert chdman verify -i "Baldur's Gate - Dark Alliance (USA).chd" > /dev/null 2>&1 &&
    assert no_leftovers && assert [ -s compressman.log ] && assert has_output "1 ok, 0 failed" && ok
}

sel zip_cd_iso_ext && {
  t zip_cd_iso_ext
  # CD game whose raw 2352 image is named .iso (what the user's inner log suggests)
  $MK cd "Ico (USA).iso" 700 2
  zip -q "Ico (USA).zip" "Ico (USA).iso" && rm "Ico (USA).iso"
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Ico (USA).chd" ] && assert [ ! -e "Ico (USA).zip" ] &&
    assert [ "$(chd_kind "Ico (USA).chd")" = cd ] && assert [ "$(chd_track "Ico (USA).chd")" = TYPE:MODE2_RAW ] &&
    assert has_output "converting (cd" && assert no_leftovers && ok
}

sel zip_bin_cue && {
  t zip_bin_cue
  $MK cd "Resident Evil - Outbreak - File #2 (USA).bin" 512 2
  printf 'FILE "Resident Evil - Outbreak - File #2 (USA).bin" BINARY\r\n  TRACK 01 MODE2/2352\r\n    INDEX 01 00:00:00\r\n' > "Resident Evil - Outbreak - File #2 (USA).cue"
  zip -q "Resident Evil - Outbreak - File #2 (USA).zip" "Resident Evil - Outbreak - File #2 (USA).bin" "Resident Evil - Outbreak - File #2 (USA).cue"
  rm "Resident Evil - Outbreak - File #2 (USA)."{bin,cue}
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Resident Evil - Outbreak - File #2 (USA).chd" ] &&
    assert [ ! -e "Resident Evil - Outbreak - File #2 (USA).zip" ] &&
    assert [ "$(chd_track "Resident Evil - Outbreak - File #2 (USA).chd")" = TYPE:MODE2_RAW ] && assert no_leftovers && ok
}

sel loose_iso && {
  t loose_iso
  $MK dvd "Tony Hawk's Underground (USA).iso" 777
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Tony Hawk's Underground (USA).chd" ] && assert [ ! -e "Tony Hawk's Underground (USA).iso" ] &&
    assert [ "$(chd_kind "Tony Hawk's Underground (USA).chd")" = dvd ] && assert no_leftovers && ok
}

sel loose_bin_nocue && {
  t loose_bin_nocue
  $MK cd "Weird & Name, The (Europe) (En,Fr).bin" 300 1
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Weird & Name, The (Europe) (En,Fr).chd" ] &&
    assert [ ! -e "Weird & Name, The (Europe) (En,Fr).bin" ] &&
    assert [ "$(chd_track "Weird & Name, The (Europe) (En,Fr).chd")" = TYPE:MODE1_RAW ] && assert no_leftovers && ok
}

sel loose_cue && {
  t loose_cue
  $MK cd "Half-Life (USA).bin" 400 2
  printf 'FILE "Half-Life (USA).bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > "Half-Life (USA).cue"
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Half-Life (USA).chd" ] && assert [ ! -e "Half-Life (USA).bin" ] &&
    assert [ ! -e "Half-Life (USA).cue" ] && assert has_output "1 ok, 0 failed" && assert no_leftovers && ok
}

sel corrupt_zip && {
  t corrupt_zip
  $MK dvd "Bully (USA).iso" 600
  zip -q "Bully (USA).zip" "Bully (USA).iso" && rm "Bully (USA).iso"
  printf '\0\0\0\0\0\0\0\0\0\0\0\0' | dd of="Bully (USA).zip" bs=1 seek=40000 conv=notrunc 2> /dev/null
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f "Bully (USA).zip" ] && assert [ ! -e "Bully (USA).chd" ] &&
    assert has_output "extraction failed" && assert has_output "FAILED: Bully (USA).zip" && assert no_leftovers && ok
}

# Stored, the image comes out whole and wrong, at its right size: only unzip's status tells.
sel corrupt_zip_stored && {
  t corrupt_zip_stored
  $MK dvd "Bully (USA).iso" 600
  zip -q0 "Bully (USA).zip" "Bully (USA).iso" && rm "Bully (USA).iso"
  printf 'damaged!' | dd of="Bully (USA).zip" bs=1 seek=400000 conv=notrunc 2> /dev/null
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f "Bully (USA).zip" ] && assert [ ! -e "Bully (USA).chd" ] &&
    assert has_output "extraction failed" && assert no_leftovers && ok
}

sel zip_extra_member && {
  t zip_extra_member
  $MK dvd "Black (USA).iso" 100
  echo hi > README.txt
  zip -q "Black (USA).zip" "Black (USA).iso" README.txt && rm "Black (USA).iso" README.txt
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f "Black (USA).zip" ] && assert [ ! -e "Black (USA).chd" ] &&
    assert has_output "unexpected member" && assert no_leftovers && ok
}

sel zip_two_images_nocue && {
  t zip_two_images_nocue
  $MK dvd a.iso 50
  $MK dvd b.iso 50
  zip -q "Two.zip" a.iso b.iso
  rm a.iso b.iso
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Two.zip ] && assert has_output "several images" && assert no_leftovers && ok
}

sel zip_subdir_member && {
  t zip_subdir_member
  mkdir sub
  $MK dvd sub/a.iso 50
  zip -q -r "Sub.zip" sub
  rm -r sub
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Sub.zip ] && assert has_output "directory" && assert no_leftovers && ok
}

sel skip_existing_chd && {
  t skip_existing_chd
  $MK dvd "God of War (USA).iso" 100
  : > "God of War (USA).chd"
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "God of War (USA).iso" ] && assert [ ! -s "God of War (USA).chd" ] &&
    assert has_output "SKIP (output exists)" && assert has_output "sources were NOT deleted" && assert no_leftovers && ok
}

sel unknown_format && {
  t unknown_format
  $MK junk "Mystery.iso" $((2048 * 100))
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Mystery.iso ] && assert [ ! -e Mystery.chd ] &&
    assert has_output "not a recognizable" && assert no_leftovers && ok
}

sel cd_size_divisible_by_2048 && {
  t cd_size_divisible_by_2048
  # 256 frames * 2352 = 602112 = 294 * 2048: createdvd would silently accept this raw CD image
  $MK cd "SSX (USA).iso" 256 2
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(chd_kind "SSX (USA).chd")" = cd ] &&
    assert [ "$(chd_track "SSX (USA).chd")" = TYPE:MODE2_RAW ] && assert no_leftovers && ok
}

sel fake_verify_fail && {
  t fake_verify_fail
  mkdir shim
  printf '#!%s\nif [ "$1" = verify ]; then echo "Raw SHA1 verification FAILED"; exit 1; fi\nexec "$REAL_CHDMAN" "$@"\n' "$SHIM_BASH" > shim/chdman
  chmod +x shim/chdman
  $MK dvd "Ico2.iso" 100
  PATH="$PWD/shim:$PATH" run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Ico2.iso ] && assert [ ! -e Ico2.chd ] && assert [ ! -e Ico2.chd.part ] &&
    assert has_output "verify FAILED" && assert no_leftovers && ok
}

sel fake_verify_silent && {
  t fake_verify_silent
  # verify exits 0 but prints nothing useful -> must NOT delete
  mkdir shim
  printf '#!%s\nif [ "$1" = verify ]; then exit 0; fi\nexec "$REAL_CHDMAN" "$@"\n' "$SHIM_BASH" > shim/chdman
  chmod +x shim/chdman
  $MK dvd "Ico3.iso" 100
  PATH="$PWD/shim:$PATH" run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Ico3.iso ] && assert [ ! -e Ico3.chd ] && assert has_output "did not report success" && assert no_leftovers && ok
}

sel fake_truncating_chdman && {
  t fake_truncating_chdman
  # chdman that quietly converts only the first half (-ib): verify passes, size check must catch it
  mkdir shim
  printf '#!%s\nif [ "$1" = createdvd ]; then exec "$REAL_CHDMAN" "$@" -ib %d; fi\nexec "$REAL_CHDMAN" "$@"\n' "$SHIM_BASH" $((2048 * 50)) > shim/chdman
  chmod +x shim/chdman
  $MK dvd "Trunc.iso" 100
  PATH="$PWD/shim:$PATH" run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Trunc.iso ] && assert [ ! -e Trunc.chd ] && assert has_output "logical size" && assert no_leftovers && ok
}

sel fake_truncating_chdman_cd && {
  t fake_truncating_chdman_cd
  # createcd cannot be truncated via options; instead swap in a cue with half the frames.
  # A wrong-type cue (MODE1/2048 for a 2352 image) is the realistic analogue: chdman happily converts.
  # 256 frames*2352 is divisible by 2048, so the frame count alone would NOT catch this.
  $MK cd "Bad.bin" 256 2
  printf 'FILE "Bad.bin" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\n' > Bad.cue
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Bad.bin ] && assert [ -f Bad.cue ] && assert [ ! -e Bad.chd ] &&
    assert has_output "cue declares 2048-byte sectors" && assert [ "$(grep -c 'candidate item' out.txt)" = 1 ] &&
    assert has_output "1 candidate item" && assert no_leftovers && ok
}

sel interrupt_sigint && {
  t interrupt_sigint
  $MK dvd "Big.iso" 6000
  mkdir shim
  printf '#!%s\nif [ "$1" = createdvd ]; then sleep 20 & wait $!; fi\nexec "$REAL_CHDMAN" "$@"\n' "$SHIM_BASH" > shim/chdman
  chmod +x shim/chdman
  set -m
  PATH="$PWD/shim:$PATH" "$SCRIPT" > out.txt 2>&1 < /dev/null &
  pid=$!
  set +m
  sleep 2
  kill -INT -- "-$pid"
  wait "$pid"
  RC=$? # whole process group, like a terminal Ctrl-C
  assert [ "$RC" = 130 ] && assert [ -f Big.iso ] && assert [ ! -e Big.chd ] && assert [ ! -e Big.chd.part ] &&
    assert has_output "interrupted by SIGINT" && assert no_leftovers && ok
}

sel interrupt_sigterm && {
  t interrupt_sigterm
  $MK dvd "Big2.iso" 6000
  mkdir shim
  printf '#!%s\nif [ "$1" = createdvd ]; then sleep 20 & wait $!; fi\nexec "$REAL_CHDMAN" "$@"\n' "$SHIM_BASH" > shim/chdman
  chmod +x shim/chdman
  set -m
  PATH="$PWD/shim:$PATH" "$SCRIPT" > out.txt 2>&1 < /dev/null &
  pid=$!
  set +m
  sleep 2
  kill -TERM "$pid"
  wait "$pid"
  RC=$? # only the script, as `kill` / systemd would
  assert [ "$RC" = 143 ] && assert [ -f Big2.iso ] && assert [ ! -e Big2.chd ] && assert [ ! -e Big2.chd.part ] && assert no_leftovers && ok
}

sel dry_run && {
  t dry_run
  $MK dvd "D.iso" 100
  $MK cd "C.iso" 100 2
  zip -q "Z.zip" D.iso
  $MK cd "Cz.iso" 128 2
  zip -q "Zc.zip" Cz.iso
  rm Cz.iso
  $MK cd "K.bin" 100 2
  printf 'FILE "K.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > K.cue
  run_script -n < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f D.iso ] && assert [ -f C.iso ] && assert [ -f Z.zip ] && assert [ -f Zc.zip ] && assert [ -f K.bin ] &&
    assert [ "$(ls -- *.chd 2> /dev/null | wc -l)" = 0 ] &&
    assert has_output "DRY-RUN: D.iso -> D.chd  [dvd" && assert has_output "DRY-RUN: C.iso -> C.chd  [cd" &&
    assert has_output "DRY-RUN: Z.zip -> Z.chd  [dvd" && assert has_output "DRY-RUN: Zc.zip -> Zc.chd  [cd" &&
    assert has_output "DRY-RUN: K.cue" && assert [ "$(grep -c DRY-RUN out.txt)" = 5 ] && assert no_leftovers && ok
}

sel idempotent_rerun && {
  t idempotent_rerun
  $MK dvd "R.iso" 100
  run_script < /dev/null
  assert [ "$RC" = 0 ] || exit
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "nothing to do" && assert [ -f R.chd ] && assert no_leftovers && ok
}

sel lock && {
  t lock
  $MK dvd "L.iso" 100
  (
    exec 9>> .compressman.lock
    flock 9
    sleep 3
  ) &
  lp=$!
  sleep 0.5
  run_script < /dev/null
  wait "$lp"
  assert [ "$RC" = 2 ] && assert has_output "already running" && assert [ -f L.iso ] && assert [ ! -e L.chd ] && ok
}

sel zip64 && {
  t zip64
  $MK dvd "Z64.iso" 200
  python3 - << 'EOF'
import zipfile
with zipfile.ZipFile("Z64.zip", "w", zipfile.ZIP_DEFLATED) as z:
    with open("Z64.iso","rb") as f, z.open("Z64.iso","w",force_zip64=True) as m: m.write(f.read())
EOF
  rm Z64.iso
  unzip -Z1 Z64.zip > /dev/null
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Z64.chd ] && assert [ ! -e Z64.zip ] && assert no_leftovers && ok
}

sel leading_dash && {
  t leading_dash
  $MK dvd ./-dash.iso 100
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f ./-dash.chd ] && assert [ ! -e ./-dash.iso ] && assert no_leftovers && ok
}

sel force_cd && {
  t force_cd
  $MK dvd "F.iso" 100
  CHD_FORCE_CD=1 run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(chd_kind F.chd)" = cd ] && assert [ "$(chd_track F.chd)" = TYPE:MODE1 ] && assert [ ! -e F.iso ] && assert no_leftovers && ok
}

sel uppercase_ext && {
  t uppercase_ext
  $MK dvd "UP.ISO" 100
  $MK dvd "Z.iso" 60
  zip -q "UPZ.ZIP" Z.iso
  rm Z.iso
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f UP.chd ] && assert [ -f UPZ.chd ] && assert [ ! -e UP.ISO ] && assert [ ! -e UPZ.ZIP ] && assert no_leftovers && ok
}

sel name_collision && {
  t name_collision
  $MK dvd "Same.iso" 100
  $MK dvd "S2.iso" 60
  zip -q "Same.zip" S2.iso
  rm S2.iso
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Same.chd ] && assert [ ! -e Same.zip ] && assert [ -f Same.iso ] &&
    assert has_output "SKIP (output exists): Same.iso" && assert no_leftovers && ok
}

sel no_space && {
  t no_space
  mkdir shim
  printf '#!%s\nif [ "$1" = --output=avail ]; then echo "Avail"; echo 1000; exit 0; fi\nexec "$REAL_DF" "$@"\n' "$SHIM_BASH" > shim/df
  chmod +x shim/df
  $MK dvd "N.iso" 100
  PATH="$PWD/shim:$PATH" run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f N.iso ] && assert [ ! -e N.chd ] && assert has_output "not enough free space" && assert no_leftovers && ok
}

sel keep_flag && {
  t keep_flag
  $MK dvd "Keep.iso" 100
  run_script -k < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Keep.chd ] && assert [ -f Keep.iso ] && assert has_output "keeping sources" && assert no_leftovers && ok
}

sel mixed_batch_exit_code && {
  t mixed_batch_exit_code
  $MK dvd "Good.iso" 100
  $MK junk "Bad.iso" 4096
  $MK dvd "Good2.iso" 60
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Good.chd ] && assert [ -f Good2.chd ] && assert [ ! -e Good.iso ] && assert [ -f Bad.iso ] &&
    assert has_output "2 ok, 1 failed" && assert no_leftovers && ok
}

sel stale_part && {
  t stale_part
  $MK dvd "Stale.iso" 100
  echo garbage > Stale.chd.part
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Stale.chd ] && assert [ ! -e Stale.chd.part ] && assert no_leftovers && ok
}

sel old_chdman && {
  t old_chdman
  mkdir shim
  printf '#!%s\necho "chdman - MAME Compressed Hunks of Data (CHD) manager 0.250"; echo "   chdman createcd: ..."; exit 0\n' "$SHIM_BASH" > shim/chdman
  chmod +x shim/chdman
  $MK dvd "O.iso" 10
  PATH="$PWD/shim:$PATH" run_script < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "too old" && assert [ -f O.iso ] && ok
}

sel bad_stems && {
  t bad_stems
  # "..zip" -> stem ".", "...iso" -> stem "..", ".iso" -> stem "": must be refused, never fed to rm -rf
  $MK dvd "..zip" 10
  $MK dvd "...iso" 10
  $MK dvd ".iso" 10
  touch canary
  run_script < /dev/null
  # (dotfiles are not globbed, so they are ignored outright; usable_stem is the belt to that brace)
  assert [ "$RC" = 0 ] && assert [ -e canary ] && assert [ -e "..zip" ] && assert [ -e "...iso" ] && assert [ -e ".iso" ] &&
    assert has_output "nothing to do" && assert no_leftovers && ok
}

sel unicode_name && {
  t unicode_name
  $MK dvd "Ōkami (Japan) – テスト.iso" 60
  zip -q "Ōkami (Japan) – テスト.zip" "Ōkami (Japan) – テスト.iso"
  rm "Ōkami (Japan) – テスト.iso"
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Ōkami (Japan) – テスト.chd" ] && assert [ ! -e "Ōkami (Japan) – テスト.zip" ] && assert no_leftovers && ok
}

sel log_unwritable && {
  t log_unwritable
  $MK dvd "LU.iso" 60
  mkdir compressman.log # a directory: every append to the run log fails
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f LU.chd ] && assert has_output "cannot write to ./compressman.log" &&
    assert [ "$(grep -c 'cannot write' out.txt)" = 1 ] && assert no_leftovers && ok
}

sel multitrack_cue && {
  t multitrack_cue
  # data + audio track in two bins, Redump style: converted via cue; frame check applies (no PREGAP cmds)
  $MK cd "MT (USA) (Track 1).bin" 300 2
  head -c $((2352 * 100)) /dev/urandom > "MT (USA) (Track 2).bin"
  printf 'FILE "MT (USA) (Track 1).bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\nFILE "MT (USA) (Track 2).bin" BINARY\n  TRACK 02 AUDIO\n    INDEX 00 00:00:00\n    INDEX 01 00:02:00\n' > "MT (USA).cue"
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "MT (USA).chd" ] && assert [ ! -e "MT (USA) (Track 1).bin" ] && assert [ ! -e "MT (USA) (Track 2).bin" ] &&
    assert [ ! -e "MT (USA).cue" ] && assert [ "$(grep -c 'candidate item' out.txt)" = 1 ] && assert has_output "1 candidate item" && assert no_leftovers && ok
}

sel zip_unreferenced_image && {
  t zip_unreferenced_image
  $MK cd a.bin 100 2
  $MK cd b.bin 100 2
  printf 'FILE "a.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > x.cue
  zip -q U.zip a.bin b.bin x.cue
  rm a.bin b.bin x.cue
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f U.zip ] && assert [ ! -e U.chd ] && assert has_output "is not part of" && assert no_leftovers && ok
}

sel path_flag && {
  t path_flag
  mkdir games elsewhere
  $MK dvd "games/P (USA).iso" 60
  $MK cd "games/Q (USA).bin" 60 2
  (cd elsewhere && "$SCRIPT" --path ../games > ../out.txt 2>&1)
  RC=$?
  assert [ "$RC" = 0 ] && assert [ -f "games/P (USA).chd" ] && assert [ -f "games/Q (USA).chd" ] &&
    assert [ ! -e "games/P (USA).iso" ] && assert [ ! -e "games/Q (USA).bin" ] &&
    assert [ -f games/compressman.log ] && assert [ ! -e elsewhere/compressman.log ] && assert [ ! -e compressman.log ] &&
    assert [ ! -e games/.compressman-work ] && assert [ ! -e "games/.Q (USA).generated.cue" ] &&
    assert has_output "starting in $SB/games" && ok
}

sel path_file_single && {
  t path_file_single
  # --path FILE converts that one file and leaves its siblings alone
  $MK dvd "A (USA).iso" 60
  $MK dvd "B (USA).iso" 60
  "$SCRIPT" --path "A (USA).iso" > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert [ -f "A (USA).chd" ] && assert [ ! -e "A (USA).iso" ] &&
    assert [ -f "B (USA).iso" ] && assert [ ! -e "B (USA).chd" ] && assert has_output "1 candidate item(s) found" && ok
}

sel path_file_in_subdir && {
  t path_file_in_subdir
  # the script chdirs into the file's directory: log and lock land there, not in $PWD
  mkdir games
  $MK dvd "games/C (USA).iso" 60
  "$SCRIPT" --path "games/C (USA).iso" > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert [ -f "games/C (USA).chd" ] && assert [ -f games/compressman.log ] &&
    assert [ ! -e compressman.log ] && ok
}

sel path_file_bin_via_cue && {
  t path_file_bin_via_cue
  # naming the .bin of a disc that has a cue must convert THROUGH the cue, not as a loose image
  $MK cd "D (USA).bin" 100 2
  printf 'FILE "D (USA).bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > "D (USA).cue"
  "$SCRIPT" --path "D (USA).bin" > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert has_output "is referenced by D (USA).cue; converting through it" &&
    assert [ -f "D (USA).chd" ] && assert [ ! -e "D (USA).bin" ] && assert [ ! -e "D (USA).cue" ] &&
    assert [ "$(chd_frames "D (USA).chd")" = 100 ] && ok
}

sel path_file_recursive_ignored && {
  t path_file_recursive_ignored
  # --recursive/--flatten have nothing to do with one file: warned and dropped, not refused
  $MK dvd "E (USA).iso" 60
  mkdir sub
  $MK dvd "sub/F (USA).iso" 60
  "$SCRIPT" --path "E (USA).iso" --recursive --flatten > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert has_output "ignored: --path names a single file" &&
    assert [ -f "E (USA).chd" ] && assert [ -f "sub/F (USA).iso" ] && ok
}

sel path_missing && {
  t path_missing
  "$SCRIPT" --path "nope/nothing.iso" > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "not a file or directory" && ok
}

sel path_flag_forms && {
  t path_flag_forms
  mkdir -p "g dir"
  $MK dvd "g dir/A.iso" 40
  "$SCRIPT" "--path=$PWD/g dir" -n > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert has_output "DRY-RUN: A.iso" || exit
  "$SCRIPT" -p "g dir" > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert [ -f "g dir/A.chd" ] && assert [ ! -e "g dir/A.iso" ] && ok
}

sel path_flag_errors && {
  t path_flag_errors
  "$SCRIPT" --path /nonexistent/dir > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "not a file or directory" || exit
  "$SCRIPT" --path > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "needs a directory or file argument" || exit
  # a FILE used to be refused here; since --path FILE it is the single-file case,
  # covered by path_file_*. Here only the absolute form is checked to convert.
  $MK dvd "F.iso" 60
  "$SCRIPT" --path "$PWD/F.iso" > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert [ -f F.chd ] && assert [ ! -e F.iso ] || exit
  "$SCRIPT" --bogus > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "unknown argument" && ok
}

sel help_flag && {
  t help_flag
  "$SCRIPT" --help > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert has_output "Usage:" && assert has_output "--path DIR" && assert [ ! -e compressman.log ] && ok
}

sel interrupt_loose_cd && {
  t interrupt_loose_cd
  # generated cue next to a loose raw-CD image must be removed on SIGTERM, the image kept
  $MK cd "LC.bin" 400 2
  mkdir shim
  printf '#!%s\nif [ "$1" = createcd ]; then sleep 20 & wait $!; fi\nexec "$REAL_CHDMAN" "$@"\n' "$SHIM_BASH" > shim/chdman
  chmod +x shim/chdman
  set -m
  PATH="$PWD/shim:$PATH" "$SCRIPT" > out.txt 2>&1 < /dev/null &
  pid=$!
  set +m
  sleep 2
  kill -TERM "$pid"
  wait "$pid"
  RC=$?
  assert [ "$RC" = 143 ] && assert [ -f LC.bin ] && assert [ ! -e LC.chd ] && assert [ ! -e LC.chd.part ] &&
    assert [ ! -e .LC.generated.cue ] && assert no_leftovers && ok
}

sel stale_generated_cue && {
  t stale_generated_cue
  # leftover from a SIGKILLed run must not break the next run
  $MK cd "SG.bin" 100 2
  echo garbage > .SG.generated.cue
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f SG.chd ] && assert [ ! -e SG.bin ] && assert [ ! -e .SG.generated.cue ] && assert no_leftovers && ok
}

sel readonly_dir && {
  t readonly_dir
  mkdir ro
  $MK dvd ro/R.iso 40
  chmod 555 ro
  "$SCRIPT" --path ro > out.txt 2>&1
  RC=$?
  chmod 755 ro
  # running as root makes every dir writable; accept either the preflight refusal or a clean run
  if [ "$(id -u)" = 0 ]; then assert [ "$RC" = 0 ] && ok; else assert [ "$RC" = 2 ] && assert has_output "not writable" && assert [ -f ro/R.iso ] && ok; fi
}

# ---------------------------------------------------------------- recursion
mk_tree() { # a nested library: top-level game, two subfolders, a hidden dir, a symlinked dir
  mkdir -p "Sub A" "Sub B/Deep" .hidden linktarget
  $MK dvd "Top.iso" 40
  $MK dvd "Sub A/Nested (USA).iso" 40
  $MK cd "Sub B/Deep/CDGame.bin" 100 2
  $MK dvd "Sub A/Z.iso" 30
  zip -q -j "Sub A/Zipped.zip" "Sub A/Z.iso"
  rm "Sub A/Z.iso"
  $MK dvd .hidden/H.iso 30
  $MK dvd linktarget/L.iso 30
  ln -s linktarget symdir
}

sel recursive_off_ignores_nested && {
  t recursive_off_ignores_nested
  mk_tree
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Top.chd ] && assert [ -f "Sub A/Nested (USA).iso" ] && assert [ -f "Sub A/Zipped.zip" ] &&
    assert [ -f "Sub B/Deep/CDGame.bin" ] && assert has_output "1 candidate item" && assert no_leftovers && ok
}

sel recursive_in_place && {
  t recursive_in_place
  mk_tree
  run_script -r < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Top.chd ] && assert [ -f "Sub A/Nested (USA).chd" ] && assert [ -f "Sub A/Zipped.chd" ] &&
    assert [ -f "Sub B/Deep/CDGame.chd" ] && assert [ ! -e "Sub A/Nested (USA).iso" ] && assert [ ! -e "Sub A/Zipped.zip" ] &&
    assert [ ! -e "Sub B/Deep/CDGame.bin" ] && assert [ ! -e "Sub B/Deep/.CDGame.generated.cue" ] &&
    assert [ -f .hidden/H.iso ] && assert [ ! -e .hidden/H.chd ] &&
    assert [ -f linktarget/L.chd ] && assert [ ! -e linktarget/L.iso ] && assert [ ! -e symdir/L.chd.part ] && assert [ "$(grep -c 'symdir/' out.txt)" = 0 ] &&
    assert has_output "5 candidate item" && assert [ -d "Sub B/Deep" ] && assert no_leftovers && ok
}

sel recursive_flatten && {
  t recursive_flatten
  mk_tree
  echo keep > "Sub B/readme.txt"
  run_script -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Top.chd ] && assert [ -f "Nested (USA).chd" ] && assert [ -f Zipped.chd ] && assert [ -f CDGame.chd ] &&
    assert [ ! -e "Sub A" ] && assert [ ! -e "Sub B/Deep" ] && assert [ -f "Sub B/readme.txt" ] &&
    assert has_output "removed empty directory: Sub A" && assert has_output "removed empty directory: Sub B/Deep" &&
    assert [ -f .hidden/H.iso ] && assert [ -f L.chd ] && assert [ ! -e linktarget ] && assert [ -L symdir ] &&
    assert [ "$(grep -c 'symdir/' out.txt)" = 0 ] && assert [ "$(chd_kind CDGame.chd)" = cd ] && assert no_leftovers && ok
}

sel flatten_alias_unnest && {
  t flatten_alias_unnest
  mkdir S
  $MK dvd S/U.iso 30
  run_script --recursive --unnest < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f U.chd ] && assert [ ! -e S ] && assert no_leftovers && ok
}

sel flatten_requires_recursive && {
  t flatten_requires_recursive
  $MK dvd X.iso 30
  run_script --flatten < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "only makes sense together with --recursive" && assert [ -f X.iso ] && ok
}

sel flatten_collision_different_content && {
  t flatten_collision_different_content
  # a lifted source colliding with a DIFFERENT top-level one gets "(1)"; nothing is skipped
  mkdir S
  $MK dvd "Same.iso" 40
  $MK dvd "S/Same.iso" 30
  run_script -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Same.chd ] && assert [ -f "Same (1).chd" ] &&
    assert [ ! -e Same.iso ] && assert [ ! -e S ] &&
    assert has_output "exists at the top level with different content; writing Same (1).chd" &&
    assert has_output "2 ok, 0 failed, 0 skipped" && ok
}

sel flatten_collision_same_content && {
  t flatten_collision_same_content
  # a lifted source IDENTICAL to one already converted under --flatten is removed, not reconverted
  mkdir S
  $MK dvd "Twin.iso" 40
  cp Twin.iso S/Twin.iso
  run_script -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Twin.chd ] && assert [ ! -e "Twin (1).chd" ] &&
    assert [ ! -e Twin.iso ] && assert [ ! -e S ] && assert [ -f .Twin.chd.src ] &&
    assert has_output "DUPLICATE (same source as Twin.chd): S/Twin.iso" &&
    assert has_output "1 duplicate(s) removed" && ok
}

sel flatten_collision_same_content_keep && {
  t flatten_collision_same_content_keep
  # --keep: the duplicate is recognised but its source stays
  mkdir S
  $MK dvd "Twin.iso" 40
  cp Twin.iso S/Twin.iso
  run_script -r --flatten -k < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Twin.chd ] && assert [ -f S/Twin.iso ] && assert [ -f Twin.iso ] &&
    assert has_output "DUPLICATE (same source as Twin.chd)" && assert has_output "keeping sources (--keep)" && ok
}

sel flatten_collision_dry_run && {
  t flatten_collision_dry_run
  # --dry-run reports both decisions and touches nothing: a duplicate is named but kept,
  # a different-content collision names its "(1)" target but writes no file
  mkdir S
  $MK dvd "Twin.iso" 40
  cp Twin.iso S/Twin.iso
  run_script -r --flatten < /dev/null
  mkdir D2
  $MK dvd "D2/Twin.iso" 30
  run_script -r --flatten -n < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f D2/Twin.iso ] && assert [ ! -e "Twin (1).chd" ] &&
    assert has_output "writing Twin (1).chd" && ok
}

sel flatten_collision_no_sidecar_falls_to_n && {
  t flatten_collision_no_sidecar_falls_to_n
  # an output made WITHOUT --flatten has no sidecar, so even IDENTICAL content cannot be
  # proven a duplicate: it gets "(1)" and nothing is deleted on a guess
  $MK dvd "Plain.iso" 40
  cp Plain.iso .stash
  run_script < /dev/null # .stash is hidden: not a candidate
  assert [ ! -e .Plain.chd.src ] || exit
  mkdir S
  mv .stash S/Plain.iso
  run_script -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Plain.chd ] && assert [ -f "Plain (1).chd" ] &&
    assert has_output "writing Plain (1).chd" && ok
}

sel flatten_collision_third_arrival && {
  t flatten_collision_third_arrival
  # three different sources with one name: Stem, Stem (1), Stem (2)
  mkdir A B
  $MK dvd "Tri.iso" 40
  $MK dvd "A/Tri.iso" 30
  $MK dvd "B/Tri.iso" 20
  run_script -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Tri.chd ] && assert [ -f "Tri (1).chd" ] && assert [ -f "Tri (2).chd" ] &&
    assert [ ! -e A ] && assert [ ! -e B ] && assert has_output "3 ok" && ok
}

sel flatten_rerun_still_skips && {
  t flatten_rerun_still_skips
  # the idempotency SKIP is untouched: a top-level source whose output exists is skipped, not "(1)"-ed
  $MK dvd "Again.iso" 40
  run_script -r --flatten -k < /dev/null
  run_script -r --flatten -k < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Again.chd ] && assert [ ! -e "Again (1).chd" ] &&
    assert has_output "SKIP (output exists): Again.iso" && ok
}

sel flatten_two_nested_collide && {
  t flatten_two_nested_collide
  # two nested sources, neither at the top level, different content: G.chd and G (1).chd, both dirs pruned
  mkdir A B
  $MK dvd A/G.iso 40
  $MK dvd B/G.iso 30
  run_script -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f G.chd ] && assert [ -f "G (1).chd" ] && assert [ ! -e A ] && assert [ ! -e B ] &&
    assert has_output "2 ok, 0 failed, 0 skipped" && ok
}

sel flatten_keep_no_prune && {
  t flatten_keep_no_prune
  mkdir S
  $MK dvd S/K.iso 30
  run_script -r --flatten -k < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f K.chd ] && assert [ -f S/K.iso ] && assert [ -d S ] && assert no_leftovers && ok
}

sel recursive_nested_cue && {
  t recursive_nested_cue
  mkdir -p "D/E"
  $MK cd "D/E/NC (USA).bin" 100 2
  printf 'FILE "NC (USA).bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > "D/E/NC (USA).cue"
  run_script -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "NC (USA).chd" ] && assert [ ! -e D ] && assert has_output "1 candidate item" && assert no_leftovers && ok
}

sel recursive_dry_run && {
  t recursive_dry_run
  mk_tree
  run_script -r --flatten -n < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "DRY-RUN: Sub A/Nested (USA).iso -> Nested (USA).chd" && assert has_output "DRY-RUN: Sub B/Deep/CDGame.bin -> CDGame.chd" &&
    assert [ -f "Sub A/Nested (USA).iso" ] && assert [ "$(ls -- *.chd 2> /dev/null | wc -l)" = 0 ] && assert [ -d "Sub B/Deep" ] && ok
}

sel recursive_nested_failure_keeps_dir && {
  t recursive_nested_failure_keeps_dir
  mkdir S
  $MK junk S/Bad.iso 4096
  $MK dvd S/Good.iso 30
  run_script -r --flatten < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Good.chd ] && assert [ -f S/Bad.iso ] && assert [ -d S ] && assert has_output "1 ok, 1 failed" && assert no_leftovers && ok
}

sel recursive_interrupt_nested_cd && {
  t recursive_interrupt_nested_cd
  mkdir S
  $MK cd S/IC.bin 400 2
  mkdir shim
  printf '#!%s\nif [ "$1" = createcd ]; then sleep 20 & wait $!; fi\nexec "$REAL_CHDMAN" "$@"\n' "$SHIM_BASH" > shim/chdman
  chmod +x shim/chdman
  set -m
  PATH="$PWD/shim:$PATH" "$SCRIPT" -r --flatten > out.txt 2>&1 < /dev/null &
  pid=$!
  set +m
  sleep 2
  kill -TERM "$pid"
  wait "$pid"
  RC=$?
  assert [ "$RC" = 143 ] && assert [ -f S/IC.bin ] && assert [ ! -e IC.chd ] && assert [ ! -e IC.chd.part ] && assert [ ! -e S/.IC.generated.cue ] && assert no_leftovers && ok
}

sel encrypted_zip_no_hang && {
  t encrypted_zip_no_hang
  $MK dvd "Enc.iso" 40
  zip -q -P secret "Enc.zip" Enc.iso
  rm Enc.iso
  # stdin is a terminal-like pipe here on purpose: unzip must not be able to prompt
  timeout 20 "$SCRIPT" > out.txt 2>&1 < <(sleep 30)
  RC=$?
  assert [ "$RC" = 1 ] && assert [ -f Enc.zip ] && assert [ ! -e Enc.chd ] && assert has_output "extraction failed" && assert no_leftovers && ok
}

sel scan_error_warns_continues && {
  t scan_error_warns_continues
  mkdir S
  $MK dvd S/G.iso 40
  mkdir shim
  printf '#!%s\n"$REAL_FIND" "$@"; echo "find: ./lost+found: Permission denied" >&2; exit 1\n' "$SHIM_BASH" > shim/find
  chmod +x shim/find
  PATH="$PWD/shim:$PATH" run_script -r < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f S/G.chd ] && assert [ ! -e S/G.iso ] && assert has_output "could not be scanned" &&
    assert has_output "lost+found" && assert has_output "1 subdirectory scan error" && assert has_output "1 ok, 0 failed" && assert no_leftovers && ok
}

sel failure_log_excerpt_kept && {
  t failure_log_excerpt_kept
  mkdir shim
  printf '#!%s\nif [ "$1" = createdvd ]; then echo "simulated chdman explosion"; exit 3; fi\nexec "$REAL_CHDMAN" "$@"\n' "$SHIM_BASH" > shim/chdman
  chmod +x shim/chdman
  $MK dvd "X.iso" 40
  PATH="$PWD/shim:$PATH" run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f X.iso ] && assert grep -q "converter output for X.iso" compressman.log && assert grep -q "simulated chdman explosion" compressman.log &&
    assert has_output "simulated chdman explosion" && assert no_leftovers && ok
}

# ---------------------------------------------------------------- archive kinds (ps2 fixtures)
sel arc_gz_single && {
  t arc_gz_single
  $MK dvd "Game (USA).iso" 60
  gzip "Game (USA).iso"
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Game (USA).chd" ] && assert [ ! -e "Game (USA).iso.gz" ] && assert no_leftovers && ok
}

sel arc_xz_single && {
  t arc_xz_single
  $MK cd "CDGame.iso" 200 2
  xz "CDGame.iso"
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f CDGame.chd ] && assert [ "$(chd_kind CDGame.chd)" = cd ] && assert [ ! -e CDGame.iso.xz ] && assert no_leftovers && ok
}

sel arc_7z_single && {
  t arc_7z_single
  $MK dvd "Baldur's Gate (USA).iso" 60
  "$SEVENZ" a -bd -bso0 "Baldur's Gate (USA).7z" "Baldur's Gate (USA).iso" && rm "Baldur's Gate (USA).iso"
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Baldur's Gate (USA).chd" ] && assert [ ! -e "Baldur's Gate (USA).7z" ] && assert no_leftovers && ok
}

sel arc_7z_bin_cue && {
  t arc_7z_bin_cue
  $MK cd "R.bin" 100 2
  printf 'FILE "R.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > R.cue
  "$SEVENZ" a -bd -bso0 "R.7z" R.bin R.cue && rm R.bin R.cue
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f R.chd ] && assert [ "$(chd_track R.chd)" = TYPE:MODE2_RAW ] && assert [ ! -e R.7z ] && assert no_leftovers && ok
}

sel arc_tar_family && {
  t arc_tar_family
  $MK dvd A.iso 30
  tar czf "A (USA).tar.gz" A.iso
  rm A.iso
  $MK dvd B.iso 30
  tar czf "B.tgz" B.iso
  rm B.iso
  $MK dvd C.iso 30
  tar cJf "C.tar.xz" C.iso
  rm C.iso
  $MK dvd D.iso 30
  tar cf "D.tar" D.iso
  rm D.iso
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "A (USA).chd" ] && assert [ -f B.chd ] && assert [ -f C.chd ] && assert [ -f D.chd ] &&
    assert [ ! -e "A (USA).tar.gz" ] && assert [ ! -e B.tgz ] && assert [ ! -e C.tar.xz ] && assert [ ! -e D.tar ] && assert has_output "4 ok, 0 failed" && assert no_leftovers && ok
}

sel arc_gz_no_inner_ext && {
  t arc_gz_no_inner_ext
  $MK dvd "Raw.iso" 30
  mv Raw.iso Raw
  gzip Raw
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Raw.chd ] && assert [ ! -e Raw.gz ] && assert no_leftovers && ok
}

sel arc_stem_iso_7z && {
  t arc_stem_iso_7z
  $MK dvd "S.iso" 30
  "$SEVENZ" a -bd -bso0 "S.iso.7z" S.iso && rm S.iso
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f S.chd ] && assert [ ! -e S.iso.7z ] && ok
}

sel arc_7z_subdir_refused && {
  t arc_7z_subdir_refused
  mkdir sub
  $MK dvd sub/X.iso 30
  "$SEVENZ" a -bd -bso0 X.7z sub && rm -r sub
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f X.7z ] && assert has_output "directory" && assert no_leftovers && ok
}

sel arc_tar_extra_member_refused && {
  t arc_tar_extra_member_refused
  $MK dvd Y.iso 30
  echo hi > readme.txt
  tar czf Y.tar.gz Y.iso readme.txt
  rm Y.iso readme.txt
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Y.tar.gz ] && assert has_output "unexpected member" && assert no_leftovers && ok
}

sel arc_missing_7z_tool && {
  t arc_missing_7z_tool
  mkdir bin
  for tname in bash chdman unzip flock stat df od tee numfmt find sort dirname mktemp rm mkdir mv sync tr sed grep awk head tail cut date rmdir tar gzip xz cat ls id uname sleep touch printf env; do p=$(command -v $tname) && ln -s "$p" bin/$tname; done
  $MK dvd Z.iso 30
  "$SEVENZ" a -bd -bso0 Z.7z Z.iso && rm Z.iso
  PATH="$PWD/bin" "$SCRIPT" > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "7zz/7z/7za is required" && assert [ -f Z.7z ] && ok
}

sel arc_dry_run_kinds && {
  t arc_dry_run_kinds
  $MK dvd G.iso 30
  gzip G.iso
  $MK cd H.iso 128 2
  "$SEVENZ" a -bd -bso0 H.7z H.iso && rm H.iso
  run_script -n < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "DRY-RUN: G.iso.gz -> G.chd  [dvd" && assert has_output "DRY-RUN: H.7z -> H.chd  [cd" && assert [ -f G.iso.gz ] && assert [ -f H.7z ] && ok
}

sel arc_rar_single_and_cue && {
  t arc_rar_single_and_cue
  $MK dvd "Game (USA).iso" 60
  $MKR "Game (USA).rar" "Game (USA).iso"
  rm "Game (USA).iso"
  $MK cd R.bin 100 2
  printf 'FILE "R.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > R.cue
  $MKR R.iso.rar R.bin R.cue
  rm R.bin R.cue
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Game (USA).chd" ] && assert [ ! -e "Game (USA).rar" ] && assert [ -f R.chd ] && assert [ ! -e R.iso.rar ] &&
    assert [ "$(chd_track R.chd)" = TYPE:MODE2_RAW ] && assert has_output "2 ok, 0 failed" && assert no_leftovers && ok
}

sel arc_rar_refusals && {
  t arc_rar_refusals
  $MK dvd A.iso 30
  $MKR D.rar --dir sub A.iso
  $MKR V.rar --volume A.iso
  rm A.iso
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f D.rar ] && assert [ -f V.rar ] && assert has_output "contains a directory" && assert has_output "multi-volume RAR" && assert no_leftovers && ok
}

sel arc_rar_dry_run_and_missing_tool && {
  t arc_rar_dry_run_and_missing_tool
  $MK cd C.iso 128 2
  $MKR C.rar C.iso
  rm C.iso
  run_script -n < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "DRY-RUN: C.rar -> C.chd  [cd" && assert [ -f C.rar ] || exit
  mkdir bin
  for tname in bash chdman unzip flock stat df od tee numfmt find sort dirname mktemp rm mkdir mv sync tr sed grep awk head tail cut date rmdir tar gzip xz cat ls id uname sleep touch printf env; do p=$(command -v $tname) && ln -s "$p" bin/$tname; done
  PATH="$PWD/bin" "$SCRIPT" > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "unrar is required" && assert [ -f C.rar ] && ok
}

sel arc_rar_corrupt && {
  t arc_rar_corrupt
  $MK dvd K.iso 60
  $MKR K.rar K.iso
  rm K.iso
  printf '\0\0\0\0\0\0\0\0' | dd of=K.rar bs=1 seek=60000 conv=notrunc 2> /dev/null
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f K.rar ] && assert [ ! -e K.chd ] && assert has_output "extraction failed" && assert no_leftovers && ok
}

# ---------------------------------------------------------------- CLI
# ---------------------------------------------------------------- --decompress
sel decompress_dvd_roundtrip && {
  t decompress_dvd_roundtrip
  # a DVD CHD comes back as the identical .iso, and the CHD is deleted
  $MK dvd D.iso 60
  s=$(sha1sum D.iso | cut -c1-40)
  run_script < /dev/null
  assert [ -f D.chd ] || exit
  run_script --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f D.iso ] && assert [ ! -e D.chd ] && assert [ "$(sha1sum D.iso | cut -c1-40)" = "$s" ] &&
    assert has_output "mode=decompress" && assert has_output "extracting (dvd)" && assert has_output "1 ok, 0 failed" && ok
}

sel decompress_cd_roundtrip && {
  t decompress_cd_roundtrip
  # a CD CHD comes back as cue+bin with the bin byte-identical and the cue naming the bin
  $MK cd C.bin 100 2
  printf 'FILE "C.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > C.cue
  s=$(sha1sum C.bin | cut -c1-40)
  run_script < /dev/null
  assert [ -f C.chd ] || exit
  run_script --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f C.cue ] && assert [ -f C.bin ] && assert [ ! -e C.chd ] &&
    assert [ "$(sha1sum C.bin | cut -c1-40)" = "$s" ] && assert grep -q 'FILE "C.bin"' C.cue &&
    assert has_output "extracting (cd)" && ok
}

sel decompress_keep && {
  t decompress_keep
  $MK dvd K.iso 60
  run_script < /dev/null
  run_script --decompress -k < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f K.iso ] && assert [ -f K.chd ] && assert has_output "keeping sources (--keep)" && ok
}

sel decompress_dry_run && {
  t decompress_dry_run
  $MK dvd N.iso 60
  $MK cd M.bin 50 2
  printf 'FILE "M.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > M.cue
  run_script < /dev/null
  run_script --decompress -n < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f N.chd ] && assert [ -f M.chd ] && assert [ ! -e N.iso ] && assert [ ! -e M.bin ] &&
    assert has_output "DRY-RUN: N.chd -> N.iso  [dvd" && assert has_output "DRY-RUN: M.chd -> M.cue + M.bin  [cd" && ok
}

sel decompress_skips_existing && {
  t decompress_skips_existing
  # the idempotency skip works in reverse too: an .iso already there means the CHD is left alone
  $MK dvd S.iso 60
  run_script -k < /dev/null
  run_script --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f S.chd ] && assert [ -f S.iso ] && assert has_output "SKIP (output exists): S.chd" && ok
}

sel decompress_refuses_stray_bin && {
  t decompress_refuses_stray_bin
  # a .bin with no .cue is not the primary output, but must stop the extraction too:
  # nothing overwritten, the CHD kept
  $MK cd T.bin 100 2
  printf 'FILE "T.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > T.cue
  run_script < /dev/null
  assert [ -f T.chd ] || exit
  printf 'stray' > T.bin
  run_script --decompress < /dev/null
  assert [ "$RC" != 0 ] && assert [ -f T.chd ] && assert [ ! -e T.cue ] && assert [ "$(cat T.bin)" = stray ] &&
    assert has_output "T.bin already exists; not extracted" && ok
}

sel decompress_recursive_flatten && {
  t decompress_recursive_flatten
  # nested CHDs are lifted to the top, their folders pruned, and a collision gets "(1)"
  mkdir A B
  $MK dvd A/G.iso 40
  $MK dvd B/G.iso 30
  run_script -r < /dev/null
  assert [ -f A/G.chd ] && assert [ -f B/G.chd ] || exit
  run_script --decompress -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f G.iso ] && assert [ -f "G (1).iso" ] && assert [ ! -e A ] && assert [ ! -e B ] &&
    assert has_output "2 ok, 0 failed" && ok
}

sel decompress_refuses_junk && {
  t decompress_refuses_junk
  # a file with the .chd extension but no CHD magic is refused, kept, and counted as failed
  head -c 4096 /dev/urandom > Fake.chd
  run_script --decompress < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Fake.chd ] && assert has_output "not a ps2 chd this script can reverse" && ok
}

sel decompress_path_file && {
  t decompress_path_file
  $MK dvd P.iso 60
  $MK dvd Q.iso 60
  run_script < /dev/null
  "$SCRIPT" --decompress --path P.chd > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert [ -f P.iso ] && assert [ ! -e P.chd ] && assert [ -f Q.chd ] && assert [ ! -e Q.iso ] && ok
}

sel decompress_ignores_sources && {
  t decompress_ignores_sources
  # in reverse mode an .iso beside a .chd is not a candidate and is untouched
  $MK dvd R.iso 60
  run_script < /dev/null
  $MK dvd Other.iso 40
  run_script --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f R.iso ] && assert [ -f Other.iso ] && assert [ ! -e Other.chd ] && ok
}

sel decompress_m3u_set && {
  t decompress_m3u_set
  # a grouped 2-disc set comes back as cue+bin per disc with the playlist rewritten, not deleted
  g="Set (USA)"
  mk_ps1_set "$g (Disc 1)"
  mk_ps1_set "$g (Disc 2)"
  run_ps1 --m3u < /dev/null
  assert [ -f "$g/$g.m3u" ] && assert [ -f "$g/$g (Disc 1).chd" ] || exit
  run_ps1 --decompress -r < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "$g/$g (Disc 1).cue" ] && assert [ -f "$g/$g (Disc 2).bin" ] &&
    assert [ ! -e "$g/$g (Disc 1).chd" ] && assert [ -f "$g/$g.m3u" ] &&
    assert [ "$(cat "$g/$g.m3u")" = "$(printf '%s\n%s' "$g (Disc 1).cue" "$g (Disc 2).cue")" ] &&
    assert has_output "now lists $g (Disc 1).cue" && ok
}

sel decompress_removes_flatten_sidecar && {
  t decompress_removes_flatten_sidecar
  # the .X.chd.src sidecar written by a --flatten compress must not survive the CHD it describes
  mkdir S
  $MK dvd S/F.iso 40
  run_script -r --flatten < /dev/null
  assert [ -f .F.chd.src ] || exit
  run_script --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f F.iso ] && assert [ ! -e F.chd ] && assert [ ! -e .F.chd.src ] && ok
}

# ---------------------------------------------------------------- gb (zip toolchain)
sel gb_basic && {
  t gb_basic
  # a GB cartridge becomes a one-member zip under its own name; the member's CRC matches the source
  $MKROM gb "Tetris (World).gb"
  c=$(gzip -1 -c "Tetris (World).gb" | tail -c8 | od -An -tx4 -N4 | tr -d ' \n')
  run_gb < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Tetris (World).zip" ] && assert [ ! -e "Tetris (World).gb" ] &&
    assert [ "$(unzip -Z1 "Tetris (World).zip")" = "Tetris (World).gb" ] &&
    assert [ "$(unzip -v "Tetris (World).zip" | awk '$1 ~ /^[0-9]+$/ && $7 ~ /^[0-9a-f]{8}$/ {print $7; exit}')" = "$c" ] &&
    assert has_output "gb rom" && assert has_output "tool=zip" && ok
}

sel gb_gbc_detected && {
  t gb_gbc_detected
  $MKROM gb "Color (USA).gbc" --gbc
  run_gb < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Color (USA).zip" ] && assert has_output "gbc rom" && ok
}

sel gb_bad_logo_refused && {
  t gb_bad_logo_refused
  # the Nintendo logo IS the signature: a .gb without it is refused and kept
  $MKROM gb "Junk.gb" --bad-logo
  run_gb < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Junk.gb ] && assert [ ! -e Junk.zip ] && assert has_output "not a recognizable gb" && ok
}

sel gb_roundtrip && {
  t gb_roundtrip
  $MKROM gb "R (Europe).gb"
  s=$(sha1sum "R (Europe).gb" | cut -c1-40)
  run_gb < /dev/null
  assert [ -f "R (Europe).zip" ] || exit
  run_gb --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "R (Europe).gb" ] && assert [ ! -e "R (Europe).zip" ] &&
    assert [ "$(sha1sum "R (Europe).gb" | cut -c1-40)" = "$s" ] && ok
}

sel gb_existing_zip_not_repacked && {
  t gb_existing_zip_not_repacked
  # a .zip is the TARGET for this console, not an archive to open: left alone, not a candidate
  $MKROM gb "A.gb"
  run_gb < /dev/null
  z=$(sha1sum A.zip | cut -c1-40)
  $MKROM gb "B.gb"
  run_gb < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(sha1sum A.zip | cut -c1-40)" = "$z" ] && assert [ -f B.zip ] &&
    assert has_output "1 candidate item(s) found" && ok
}

sel gb_dry_run_keep_recursive && {
  t gb_dry_run_keep_recursive
  mkdir Sub
  $MKROM gb "Top.gb"
  $MKROM gb "Sub/Nested.gb"
  run_gb -r -n < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Top.gb ] && assert [ -f Sub/Nested.gb ] && assert has_output "DRY-RUN: Sub/Nested.gb" || exit
  run_gb -r -k < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Top.zip ] && assert [ -f Top.gb ] && assert [ -f Sub/Nested.zip ] && assert [ -f Sub/Nested.gb ] && ok
}

sel gb_flatten_collision && {
  t gb_flatten_collision
  # the step-2 policy applies to the zip toolchain too
  mkdir S
  $MKROM gb "Dup.gb"
  cp Dup.gb S/Dup.gb
  mkdir T
  $MKROM gb "T/Dup.gb"
  run_gb -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Dup.zip ] && assert [ -f "Dup (1).zip" ] && assert [ ! -e S ] && assert [ ! -e T ] &&
    assert has_output "1 duplicate(s) removed" && ok
}

# ---------------------------------------------------------------- other zip consoles
sel gba_basic_and_refusal && {
  t gba_basic_and_refusal
  $MKROM gba "Adv (USA).gba"
  s=$(sha1sum "Adv (USA).gba" | cut -c1-40)
  run_con gba < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Adv (USA).zip" ] && assert has_output "gba rom" || exit
  run_con gba --decompress < /dev/null
  assert [ "$(sha1sum "Adv (USA).gba" | cut -c1-40)" = "$s" ] || exit
  $MKROM gba Bad.gba --bad
  run_con gba < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Bad.gba ] && assert has_output "not a recognizable gba" && ok
}

sel atari7800_header_required && {
  t atari7800_header_required
  $MKROM a78 "Game (USA).a78"
  run_con atari7800 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Game (USA).zip" ] && assert has_output "a78 rom" || exit
  $MKROM a78 Headerless.a78 --bad
  run_con atari7800 < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Headerless.a78 ] && ok
}

sel atari800_three_kinds && {
  t atari800_three_kinds
  $MKROM atr "D.atr"
  $MKROM car "C.car"
  $MKROM xex "X.xex"
  run_con atari800 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f D.zip ] && assert [ -f C.zip ] && assert [ -f X.zip ] &&
    assert has_output "atr disk" && assert has_output "car cartridge" && assert has_output "xex executable" || exit
  $MKROM atr Bad.atr --bad
  run_con atari800 < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Bad.atr ] && ok
}

sel atari2600_no_signature && {
  t atari2600_no_signature
  # explicit console, no signature: accepted by extension and SAID so; too large is refused
  $MKROM raw "Pit (USA).a26" --size 4
  run_con atari2600 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Pit (USA).zip" ] && assert has_output "no signature; accepted by extension" || exit
  $MKROM raw Huge.a26 --size 128
  run_con atari2600 < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Huge.a26 ] && ok
}

sel atari5200_no_signature && {
  t atari5200_no_signature
  $MKROM raw "S.a52" --size 16
  run_con atari5200 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f S.zip ] && assert has_output "atari5200 rom (no signature" && ok
}

sel console_list_derived && {
  t console_list_derived
  # the console list in the error is derived from PROFILE_CHAIN, so every registered console appears
  "$SCRIPT" --console bogus > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "unknown console: bogus" && assert has_output "atari5200" && assert has_output "gba" && ok
}

# ---------------------------------------------------------------- megacd / psp
sel megacd_basic && {
  t megacd_basic
  # the same 15-byte read as Saturn, one more case: SEGADISCSYSTEM -> megacd, no mismatch warning
  $MK cd "Sonic CD (USA).bin" 300 1 "SEGADISCSYSTEM  "
  printf 'FILE "Sonic CD (USA).bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' > "Sonic CD (USA).cue"
  run_con megacd < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Sonic CD (USA).chd" ] && assert [ ! -e "Sonic CD (USA).bin" ] &&
    assert no_output "disc in a --console" && ok
}

sel megacd_platform_mismatch && {
  t megacd_platform_mismatch
  $MK cd "Sat.bin" 300 1 "SEGA SEGASATURN "
  printf 'FILE "Sat.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' > Sat.cue
  run_con megacd < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "Sat.cue is a saturn disc in a --console megacd run" && ok
}

sel psp_basic_hunk_size && {
  t psp_basic_hunk_size
  # "PSP GAME" in the PVD identifies it, and createdvd MUST carry -hs 2048 (PPSSPP's requirement):
  # chdman info reports the hunk size the CHD was written with
  $MK dvd "GTA (USA).iso" 60 "PSP GAME"
  run_con psp < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "GTA (USA).chd" ] && assert no_output "disc in a --console" &&
    assert [ "$(chdman info -i "GTA (USA).chd" | awk -F': *' '/^Hunk Size:/{gsub(/[^0-9]/,"",$2); print $2}')" = 2048 ] && ok
}

sel psp_platform_mismatch && {
  t psp_platform_mismatch
  $MK dvd "PS.iso" 60 "PLAYSTATION"
  run_con psp < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "PS.iso is a playstation disc in a --console psp run" && ok
}

sel ps2_hunk_size_default_unchanged && {
  t ps2_hunk_size_default_unchanged
  # the -hs 2048 must NOT leak into other DVD profiles: a ps2 CHD keeps chdman's default hunk
  $MK dvd "P2.iso" 60
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(chdman info -i P2.chd | awk -F': *' '/^Hunk Size:/{gsub(/[^0-9]/,"",$2); print $2}')" != 2048 ] && ok
}

# ---------------------------------------------------------------- --console auto
mk_psx() { # $1 stem, ps1|ps2 -> a PLAYSTATION disc whose SYSTEM.CNF says BOOT or BOOT2
  if [ "$2" = ps2 ]; then
    $MK dvd "$1.iso" 60 PLAYSTATION --cnf 'BOOT2 = cdrom0:\SLUS_123.45;1'
  else
    $MK cd "$1.bin" 300 1 "" PLAYSTATION --cnf 'BOOT = cdrom:\SLUS_012.34;1'
    printf 'FILE "%s.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' "$1" > "$1.cue"
  fi
}

sel auto_mixed_directory && {
  t auto_mixed_directory
  # one directory, five consoles, two impostors: every file goes to its console's toolchain
  mk_psx "P1" ps1
  mk_psx "P2" ps2
  $MK cd "Sat.bin" 300 1 "SEGA SEGASATURN "
  printf 'FILE "Sat.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' > Sat.cue
  $MKROM gb "T.gb"
  $MKROM gba "A.gba"
  $MKROM raw "Myst.a26" --size 4
  head -c 3000 /dev/urandom > junk.bin
  run_con auto < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f P1.chd ] && assert [ -f P2.chd ] && assert [ -f Sat.chd ] &&
    assert [ -f T.zip ] && assert [ -f A.zip ] && assert [ -f Myst.a26 ] && assert [ -f junk.bin ] &&
    assert [ "$(chd_kind P1.chd)" = cd ] &&
    assert has_output "identified as ps1" && assert has_output "identified as ps2" && assert has_output "identified as saturn" &&
    assert has_output "identified as gb" && assert has_output "identified as gba" &&
    assert has_output "matched no signature and were left alone" && assert has_output "    Myst.a26" &&
    assert has_output "    junk.bin" && ok
} # out.txt, the harness's capture, is rightly listed too

sel auto_ps1_vs_ps2_by_system_cnf && {
  t auto_ps1_vs_ps2_by_system_cnf
  # both say PLAYSTATION in the PVD; only SYSTEM.CNF tells them apart -- and a PS2 CD (2352-byte
  # sectors, BOOT2) must still be ps2, so disc geometry is NOT what decides
  $MK cd "PS2 on CD.bin" 300 1 "" PLAYSTATION --cnf 'BOOT2 = cdrom0:\SLPM_650.00;1'
  printf 'FILE "PS2 on CD.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' > "PS2 on CD.cue"
  mk_psx "PS1" ps1
  run_con auto -n < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "1 file(s) identified as ps2" && assert has_output "1 file(s) identified as ps1" && ok
}

sel auto_never_guesses && {
  t auto_never_guesses
  # the no-signature consoles are explicit-only: an .a26 is left alone under auto even though
  # --console atari2600 would take it
  $MKROM raw "Pitfall.a26" --size 4
  run_con auto < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Pitfall.a26 ] && assert [ ! -e Pitfall.zip ] && assert has_output "left alone" && ok
}

sel auto_refuses_emulator && {
  t auto_refuses_emulator
  "$SCRIPT" --console auto --emulator pcsx2 > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "cannot be combined with --console auto" && ok
}

sel auto_recursive_flatten_keep && {
  t auto_recursive_flatten_keep
  mkdir Sub
  $MKROM gb "Sub/N.gb"
  mk_psx "Sub/D" ps2
  run_con auto -r --flatten -k < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f N.zip ] && assert [ -f D.chd ] && assert [ -f Sub/N.gb ] && assert [ -f Sub/D.iso ] && ok
}

sel auto_decompress && {
  t auto_decompress
  # reverse under auto: a .chd and a .zip are told apart by their own magic and each toolchain reverses its own
  mk_psx "G" ps2
  $MKROM gb "H.gb"
  run_con auto < /dev/null
  assert [ -f G.chd ] && assert [ -f H.zip ] || exit
  run_con auto --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f G.iso ] && assert [ -f H.gb ] && assert [ ! -e G.chd ] && assert [ ! -e H.zip ] && ok
}

# ---------------------------------------------------------------- --validate
sel validate_mixed_auto && {
  t validate_mixed_auto
  # plain, inside a CHD (CD and DVD), inside a zip, unrecognised: every row right, nothing touched
  mk_psx "P2" ps2
  run_script < /dev/null
  assert [ -f P2.chd ] || exit
  $MK cd "Sat.bin" 300 1 "SEGA SEGASATURN "
  printf 'FILE "Sat.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' > Sat.cue
  run_con saturn < /dev/null
  assert [ -f Sat.chd ] || exit
  $MKROM gb "T.gb"
  $MKROM gb "Z.gb" && zip -q Z.zip Z.gb && rm Z.gb
  head -c 3000 /dev/urandom > junk.bin
  rm -f compressman.log .compressman.lock
  s=$(ls -l -- *.chd *.gb *.zip *.bin | sha1sum)
  # the counts below include out.txt: the harness's capture file, empty at scan time, unrecognised
  run_con auto --validate < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "P2.chd" && assert grep -qE '^P2.chd +PLAYSTATION \+ BOOT2 +ps2 +true' out.txt &&
    assert grep -qE '^Sat.chd +SEGA SEGASATURN +saturn +true' out.txt &&
    assert grep -qE '^T.gb +Nintendo logo @ 0x104 +gb +true' out.txt &&
    assert grep -qE '^Z.zip +Nintendo logo @ 0x104 +gb +true' out.txt &&
    assert grep -qE '^junk.bin +[0-9a-f]{16} +- +false' out.txt &&
    assert has_output "6 file(s): 4 match, 0 other known console, 2 unrecognized" &&
    assert [ "$(ls -l -- *.chd *.gb *.zip *.bin | sha1sum)" = "$s" ] && assert [ ! -e compressman.log ] && assert [ ! -e .compressman.lock ] && ok
}

sel validate_expected_console && {
  t validate_expected_console
  # --console X: a file of another known console is "other", counted separately from unrecognised
  $MKROM gb "T.gb"
  $MKROM gba "A.gba"
  head -c 3000 /dev/urandom > junk.bin
  run_con gb --validate < /dev/null
  assert [ "$RC" = 0 ] && assert grep -qE '^T.gb .* gb +true' out.txt && assert grep -qE '^A.gba .* gba +false' out.txt &&
    assert has_output "4 file(s): 1 match, 1 other known console, 2 unrecognized" && ok
} # +1: out.txt

sel validate_no_signature_console && {
  t validate_no_signature_console
  # an explicit no-signature console cannot verify anything and says so, per row and in the summary
  $MKROM raw "Pit.a26" --size 4
  run_con atari2600 --validate < /dev/null
  assert [ "$RC" = 0 ] && assert grep -qE '^Pit.a26 +\(no signature for this console\) +- +-' out.txt &&
    assert has_output "has no signature; nothing can be verified by content" && ok
}

sel validate_csv_rfc4180 && {
  t validate_csv_rfc4180
  # every field quoted, inner quotes doubled, a comma inside a name survives
  $MKROM gb 'Quo"te, Inc.gb'
  run_con auto --validate --output-format csv < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(head -1 out.txt)" = '"File","Magic","Console","Matches"' ] &&
    assert grep -qF '"Quo""te, Inc.gb","Nintendo logo @ 0x104","gb","true"' out.txt && ok
}

sel validate_flag_conflicts && {
  t validate_flag_conflicts
  for bad in "-n" "-k" "--recursive --flatten"; do
    # shellcheck disable=SC2086
    "$SCRIPT" --validate $bad > out.txt 2>&1
    RC=$?
    assert [ "$RC" = 2 ] && assert has_output "does not apply" || exit
  done
  "$SCRIPT" --output-format csv > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "only applies to --validate" || exit
  "$SCRIPT" --validate --output-format xml > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "must be table or csv" || exit
  # two modes at once: the last must not silently win
  "$SCRIPT" --console ps2 --decompress --validate > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "cannot be combined" || exit
  "$SCRIPT" --console ps2 --validate --decompress > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "cannot be combined" && ok
}

sel validate_recursive_and_path_file && {
  t validate_recursive_and_path_file
  mkdir Sub
  $MKROM gb "Sub/N.gb"
  $MKROM gb "Top.gb"
  run_con auto --validate -r < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "Sub/N.gb" && assert has_output "3 file(s): 2 match" || exit
  "$SCRIPT" --console auto --validate --path Top.gb > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert has_output "1 file(s): 1 match" && assert no_output "Sub/N.gb" && ok
}

# ---------------------------------------------------------------- --validate --dat-path
crc32_hex() { python3 -c "import zlib,sys;print('%08x'%(zlib.crc32(open(sys.argv[1],'rb').read())&0xffffffff))" "$1"; }
mk_dat() { # $1 out, then pairs: game-name "file[:file...]" -> one <game> per pair, one <rom> per file
  # a disc game lists BOTH its bin and its cue: igir marks a CHD found only when every rom of the game is satisfied
  local out=$1 f
  shift
  {
    printf '<?xml version="1.0"?><datafile><header><name>T</name></header>\n'
    while (($#)); do
      printf '<game name="%s">' "$1"
      IFS=: read -ra files <<< "$2"
      for f in "${files[@]}"; do printf '<rom name="%s" size="%s" crc="%s"/>' "$(basename -- "$f")" "$(stat -c%s -- "$f")" "$(crc32_hex "$f")"; done
      printf '</game>\n'
      shift 2
    done
    printf '</datafile>\n'
  } > "$out"
}

sel validate_dat_column && {
  t validate_dat_column
  # plain in the DAT: found; zipped in the DAT (igir hashes the member): found; a CHD whose bin+cue
  # are in the DAT (igir's own CHD reader): found; a rom in no DAT: unused. The report is joined by path.
  command -v igir > /dev/null 2>&1 || {
    echo "  (igir not in PATH; skipped)"
    ok
    return
  }
  $MKROM gb "A.gb"
  $MKROM gb "Z.gb"
  $MKROM gb "N.gb"
  $MK cd "D.bin" 300 1 "SEGA SEGASATURN "
  printf 'FILE "D.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' > D.cue
  mkdir dats
  mk_dat dats/t.dat "A (USA)" A.gb "Z (USA)" Z.gb "D (USA)" D.bin:D.cue
  zip -q Z.zip Z.gb && rm Z.gb
  run_con saturn < /dev/null
  assert [ -f D.chd ] || exit
  rm -f compressman.log .compressman.lock
  run_con auto --validate --dat-path dats < /dev/null
  assert [ "$RC" = 0 ] && assert grep -qE '^A.gb .* true +found$' out.txt && assert grep -qE '^Z.zip .* true +found$' out.txt &&
    assert grep -qE '^D.chd .* true +found$' out.txt && assert grep -qE '^N.gb .* true +unused$' out.txt &&
    assert has_output "DAT: 3 found, 2 unused" && assert [ ! -e igir.cache ] && assert [ ! -e "$HOME/igir.cache" ] && ok
}

sel validate_dat_csv_and_file_arg && {
  t validate_dat_csv_and_file_arg
  command -v igir > /dev/null 2>&1 || {
    echo "  (igir not in PATH; skipped)"
    ok
    return
  }
  $MKROM gb "A.gb"
  mk_dat t.dat "A (USA)" A.gb
  run_con auto --validate --dat-path t.dat --output-format csv < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(head -1 out.txt)" = '"File","Magic","Console","Matches","DAT"' ] &&
    assert grep -qF '"A.gb","Nintendo logo @ 0x104","gb","true","found"' out.txt && ok
}

sel validate_dat_flag_errors && {
  t validate_dat_flag_errors
  "$SCRIPT" --console auto --dat-path nope.dat > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "only applies to --validate" || exit
  "$SCRIPT" --console auto --validate --dat-path nope.dat > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "no such file or directory" && ok
}

sel decompress_rvz_roundtrip && {
  t decompress_rvz_roundtrip
  # the dolphin reverse: an RVZ comes back as the identical .iso (dolphin-tool verify, then convert -f iso).
  # A GameCube fixture, as the forward happy-path tests use: a synthetic WII disc has no partition table
  # and dolphin-tool verify rightly refuses it (that refusal is wii_high_severity's subject)
  $MKW gc "W (USA).iso" 8
  s=$(sha1sum "W (USA).iso" | cut -c1-40)
  run_wii < /dev/null
  assert [ -f "W (USA).rvz" ] || exit
  run_wii --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "W (USA).iso" ] && assert [ ! -e "W (USA).rvz" ] &&
    assert [ "$(sha1sum "W (USA).iso" | cut -c1-40)" = "$s" ] && assert has_output "extracting (rvz)" && ok
}

sel validate_rvz_by_embedded_header && {
  t validate_rvz_by_embedded_header
  # an RVZ is identified from the disc header stored plain at 0x58 -- the same words as the ISO, no tool
  $MKW wii "W.iso" 8
  $MKW gc "G.iso" 8
  dolphin-tool convert -i W.iso -o W.rvz -f rvz -b 131072 -c zstd -l 5 > /dev/null 2>&1 # direct: verify would refuse the mock Wii disc
  dolphin-tool convert -i G.iso -o G.rvz -f rvz -b 131072 -c zstd -l 5 > /dev/null 2>&1
  rm -f W.iso G.iso
  run_con auto --validate < /dev/null
  assert [ "$RC" = 0 ] && assert grep -qE '^W.rvz +5D1C9EA3 @ 0x18 +wii +true' out.txt &&
    assert grep -qE '^G.rvz +C2339F3D @ 0x1C +gamecube +true' out.txt && ok
}

# ---------------------------------------------------------------- validate-only consoles
sel nocompress_refused_outside_validate && {
  t nocompress_refused_outside_validate
  # n64/nds/3ds exist for --validate; compress and decompress refuse with the reason
  $MKROM n64 "M.z64"
  run_con n64 < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "is validate-only" && assert [ -f M.z64 ] || exit
  run_con n64 --decompress < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "is validate-only" && ok
}

sel n64_three_byte_orders && {
  t n64_three_byte_orders
  $MKROM n64 "A.z64" z64
  $MKROM n64 "B.v64" v64
  $MKROM n64 "C.n64" n64
  head -c 65536 /dev/urandom > D.z64
  run_con n64 --validate < /dev/null
  assert [ "$RC" = 0 ] && assert grep -qE '^A.z64 .* n64 +true' out.txt && assert grep -qE '^B.v64 .* n64 +true' out.txt &&
    assert grep -qE '^C.n64 .* n64 +true' out.txt && assert grep -qE '^D.z64 .* - +false' out.txt && ok
}

sel nds_and_3ds_signatures && {
  t nds_and_3ds_signatures
  $MKROM nds "G.nds"
  $MKROM nds "Bad.nds" --bad
  $MKROM 3ds "H.3ds"
  $MKROM 3ds "Bad.3ds" --bad
  run_con auto --validate < /dev/null
  assert [ "$RC" = 0 ] && assert grep -qE '^G.nds +Nintendo logo @ 0xC0 \+ CF56 +nds +true' out.txt &&
    assert grep -qE '^H.3ds +NCSD @ 0x100 +3ds +true' out.txt &&
    assert grep -qE '^Bad.nds .* - +false' out.txt && assert grep -qE '^Bad.3ds .* - +false' out.txt && ok
}

sel auto_leaves_validate_only_alone && {
  t auto_leaves_validate_only_alone
  # auto in compress mode: the .nds is identified, named as validate-only, and does not end the run
  $MKROM nds "G.nds"
  $MKROM gb "T.gb"
  run_con auto < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f T.zip ] && assert [ -f G.nds ] &&
    assert has_output "identified as nds, which is validate-only; left alone" && ok
}

# ---------------------------------------------------------------- cross-feature (review)
sel review_zip_reverse_collision && {
  t review_zip_reverse_collision
  # the (n) stem must reach the zip member: two Same.zip lifted give Same.gb and Same (1).gb
  mkdir A B
  $MKROM gb "A/Same.gb"
  $MKROM gb "B/Same.gb"
  run_gb -r < /dev/null
  assert [ -f A/Same.zip ] || exit
  run_gb --decompress -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Same.gb ] && assert [ -f "Same (1).gb" ] && assert [ ! -e A ] && assert [ ! -e B ] &&
    assert has_output "2 ok, 0 failed" && ok
}

sel review_m3u_moves_flatten_sidecar && {
  t review_m3u_moves_flatten_sidecar
  # a CHD grouped by --m3u takes its --flatten sidecar with it; nothing is orphaned at the top
  mkdir Sub
  mk_ps1_set "G (USA) (Disc 1)"
  mk_ps1_set "G (USA) (Disc 2)"
  (cd Sub && mk_ps1_set "H (USA)")
  run_ps1 -r --flatten --m3u < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "G (USA)/G (USA) (Disc 1).chd" ] && assert [ -f "G (USA)/.G (USA) (Disc 1).chd.src" ] &&
    assert [ ! -e ".G (USA) (Disc 1).chd.src" ] && assert [ -f "H (USA).chd" ] && assert [ -f ".H (USA).chd.src" ] && ok
}

sel review_validate_skips_playlists && {
  t review_validate_skips_playlists
  # a playlist the script wrote is not a game and must not appear (or count) in the report; and a disc whose
  # PVD says PLAYSTATION but has no readable SYSTEM.CNF is reported as the family, not as unrecognised
  $MK cd "S (USA) (Disc 1).bin" 300 2 "" PLAYSTATION
  printf 'FILE "S (USA) (Disc 1).bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > "S (USA) (Disc 1).cue"
  $MK cd "S (USA) (Disc 2).bin" 300 2 "" PLAYSTATION
  printf 'FILE "S (USA) (Disc 2).bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > "S (USA) (Disc 2).cue"
  run_ps1 --m3u < /dev/null
  assert [ -f "S (USA)/S (USA).m3u" ] || exit
  rm -f compressman.log .compressman.lock
  run_con ps1 --validate -r < /dev/null
  assert [ "$RC" = 0 ] && assert no_output ".m3u" &&
    assert grep -qE 'Disc 1\).chd +PLAYSTATION \(SYSTEM.CNF not readable\) +ps1\|ps2 +true' out.txt &&
    assert has_output "2 match, 0 other known console, 1 unrecognized" && ok
} # the 1: the harness's out.txt

sel help_flag_when_wrapped && {
  t help_flag_when_wrapped
  # THE SUITE RUNS THE RAW SCRIPT (see nix/checks.nix), so it cannot see what the PACKAGED
  # binary does. writeShellApplication (nixpkgs' trivial-builders) puts before this file's text:
  # its shebang -- runtimeShell, an absolute bash -- three `set -o` lines, a blank line, `export
  # PATH=...`, and a blank line; usage() used to read from line 2 and printed those instead of the
  # help. Build a copy with that exact preamble and assert the help is identical to the raw
  # script's. The shebang is an absolute bash, as runtimeShell is: generated here, it escapes the
  # derivation's patchShebangs, and the builder has no /usr/bin/env (126, "bad interpreter").
  raw=$("$COMPRESSMAN_RAW" --help)
  rawrc=$?
  {
    printf '#!%s\nset -o errexit\nset -o nounset\nset -o pipefail\n\nexport PATH="%s"\n\n' "$(command -v bash)" "$PATH"
    cat "$COMPRESSMAN_RAW"
  } > wrapped.sh
  chmod +x wrapped.sh
  wrapped=$(./wrapped.sh --help)
  wrc=$?
  printf '%s\n' "$wrapped" > out.txt
  assert [ "$rawrc" = 0 ] && assert [ "$wrc" = 0 ] && assert [ "$wrapped" = "$raw" ] &&
    assert has_output "Usage:" && assert no_output "set -o errexit" && ok
}

sel console_required && {
  t console_required
  $MK dvd C.iso 10
  "${COMPRESSMAN:-$HERE/../../tools/compressman.sh}" > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "console is required" && assert [ -f C.iso ] || exit
  "${COMPRESSMAN:-$HERE/../../tools/compressman.sh}" --console psx > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 2 ] && assert has_output "unknown console" && ok
}

sel emulator_hint && {
  t emulator_hint
  $MK dvd E.iso 40
  run_script --emulator NetherSX2 < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(chd_kind E.chd)" = cd ] || exit
  $MK dvd F.iso 40
  run_script --emulator dolphin < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "not a ps2 emulator" && assert [ -f F.iso ] && ok
}

sel ps2_zstd_default && {
  t ps2_zstd_default
  $MK dvd Z.iso 40
  $MK cd W.iso 100 2
  run_script < /dev/null
  cz=$(chdman info -i Z.chd 2> /dev/null | grep Compression || :)
  cw=$(chdman info -i W.chd 2> /dev/null | grep Compression || :)
  assert [ "$RC" = 0 ] && assert has_output "codecs zstd" && assert has_output "codecs cdzs,cdfl" &&
    assert test "${cz#*zstd}" != "$cz" && assert test "${cw#*cdzs}" != "$cw" && ok
}

# ---------------------------------------------------------------- wii
sel wii_gc_small && {
  t wii_gc_small
  $MKW gc "Small (USA).iso" 8
  run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Small (USA).rvz" ] && assert [ ! -e "Small (USA).iso" ] && assert rvz_ok "Small (USA).rvz" &&
    assert has_output "Severity: Low" && assert has_output "cross-checking SHA-1" && assert no_leftovers && ok
}

sel wii_gc_fullsize_clean && {
  t wii_gc_fullsize_clean
  $MKW gc Full.iso 1
  truncate -s 1459978240 Full.iso
  run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Full.rvz ] && assert [ ! -e Full.iso ] && assert [ "$(grep -c Severity out.txt)" = 0 ] && assert no_leftovers && ok
}

sel wii_high_severity && {
  t wii_high_severity
  $MKW wii W.iso 8
  run_wii < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f W.iso ] && assert [ ! -e W.rvz ] && assert has_output "High-severity" && assert no_leftovers || exit
  WII_ALLOW_PROBLEMS=1 run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f W.rvz ] && assert [ ! -e W.iso ] && assert no_leftovers && ok
}

sel wii_junk_refused && {
  t wii_junk_refused
  $MK junk J.iso 4096
  run_wii < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f J.iso ] && assert has_output "not a recognizable wii" && assert no_leftovers && ok
}

sel wii_nkit_refused && {
  t wii_nkit_refused
  $MKW gc N.iso 8
  printf 'NKIT' | dd of=N.iso bs=1 seek=512 conv=notrunc 2> /dev/null
  run_wii < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f N.iso ] && assert has_output "NKit image" && assert no_leftovers && ok
}

sel wii_kept_kinds && {
  t wii_kept_kinds
  $MKW gc K.iso 8
  dolphin-tool convert -i K.iso -o already.rvz -f rvz -b 131072 -c zstd -l 1 > /dev/null 2>&1
  mv already.rvz "Already.iso"
  rm K.iso
  printf 'CISO' > C.iso
  head -c 100000 /dev/zero >> C.iso
  printf '\0\0\0\x20Is\0\0' > V.wad
  head -c 5000 /dev/urandom >> V.wad
  run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Already.iso ] && assert [ -f C.iso ] && assert [ -f V.wad ] && assert has_output "0 ok, 0 failed, 0 skipped, 3 kept" &&
    assert has_output "KEPT (rvz (already compressed)" && assert has_output "KEPT (ciso" && assert has_output "KEPT (not a disc image" && assert no_leftovers && ok
}

sel wii_wbfs_wit && {
  t wii_wbfs_wit
  $MKW gc g.iso 1
  truncate -s 1459978240 g.iso
  $MKW wbfs "Whole (USA).wbfs" g.iso
  $MKW wbfs "Split (USA).wbfs" g.iso 3145728
  rm g.iso
  run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Whole (USA).rvz" ] && assert [ -f "Split (USA).rvz" ] && assert [ ! -e "Split (USA).wbfs" ] && assert [ ! -e "Split (USA).wbf1" ] &&
    assert has_output "wbfs via wit" && assert has_output "with wit (1 split part(s))" && assert has_output "2 ok, 0 failed" && assert no_leftovers && ok
}

sel wii_wbfs_internal && {
  t wii_wbfs_internal
  $MKW gc g.iso 1
  truncate -s 1459978240 g.iso
  $MKW wbfs "I.wbfs" g.iso 3145728
  rm g.iso
  # the built-in rebuild budgets the dual-layer size (9.4 GB); the sandbox may have less, and the file is sparse anyway
  mkdir shim
  printf '#!%s\nif [ "$1" = --output=avail ]; then echo Avail; echo 50000000000; exit 0; fi\nexec "$REAL_DF" "$@"\n' "$SHIM_BASH" > shim/df
  chmod +x shim/df
  WII_WBFS_TOOL=internal PATH="$PWD/shim:$PATH" run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f I.rvz ] && assert [ ! -e I.wbfs ] && assert [ ! -e I.wbf1 ] && assert has_output "built-in" && assert has_output "SHA-1 of I.wbfs vs output" && assert no_leftovers && ok
}

sel wii_wbfs_gap && {
  t wii_wbfs_gap
  $MKW gc g.iso 1
  truncate -s 1459978240 g.iso
  $MKW wbfs "P.wbfs" g.iso 3145728
  mv P.wbf1 P.wbf2
  rm g.iso
  run_wii < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f P.wbfs ] && assert [ -f P.wbf2 ] && assert [ ! -e P.rvz ] && assert has_output "earlier part is missing" && assert no_leftovers && ok
}

sel wii_sha1_mismatch_shim && {
  t wii_sha1_mismatch_shim
  mkdir shim
  printf '#!%s\nif [ "$1" = verify ] && [ "$5" = sha1 ] && [[ "$3" == *.part ]]; then echo 0000000000000000000000000000000000000000; exit 0; fi\nexec "$REAL_DOLPHIN" "$@"\n' "$SHIM_BASH" > shim/dolphin-tool
  chmod +x shim/dolphin-tool
  $MKW gc M.iso 8
  PATH="$PWD/shim:$PATH" run_wii < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f M.iso ] && assert [ ! -e M.rvz ] && assert [ ! -e M.rvz.part ] && assert has_output "SHA-1 mismatch" && assert no_leftovers && ok
}

sel wii_no_verdict_shim && {
  t wii_no_verdict_shim
  mkdir shim
  printf '#!%s\nif [ "$1" = verify ] && [ "$#" = 3 ]; then echo "SHA1: abc"; exit 0; fi\nexec "$REAL_DOLPHIN" "$@"\n' "$SHIM_BASH" > shim/dolphin-tool
  chmod +x shim/dolphin-tool
  $MKW gc M2.iso 8
  PATH="$PWD/shim:$PATH" run_wii < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f M2.iso ] && assert [ ! -e M2.rvz ] && assert has_output "no 'Problems Found' verdict" && assert no_leftovers && ok
}

sel wii_exit_crash_tolerance && {
  t wii_exit_crash_tolerance
  # a dolphin-tool that writes the RVZ completely and then dies by signal (Dolphin 2603+ behaviour)
  mkdir shim
  printf '#!%s\n"$REAL_DOLPHIN" "$@"; rc=$?\nif [ "$1" = convert ]; then kill -SEGV $$; fi\nexit $rc\n' "$SHIM_BASH" > shim/dolphin-tool
  chmod +x shim/dolphin-tool
  $MKW gc T.iso 8
  PATH="$PWD/shim:$PATH" run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f T.rvz ] && assert [ ! -e T.iso ] && assert has_output "died from signal 11 after producing output" && assert no_leftovers || exit
  $MKW gc U.iso 8
  WII_STRICT_EXIT=1 PATH="$PWD/shim:$PATH" run_wii < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f U.iso ] && assert [ ! -e U.rvz ] && assert has_output "convert failed (exit 139)" && assert no_leftovers && ok
}

sel wii_zip_and_dry_run && {
  t wii_zip_and_dry_run
  $MKW gc Zg.iso 8
  zip -q "Zipped GC.zip" Zg.iso && rm Zg.iso
  $MKW wii Wd.iso 8
  $MKW gc g.iso 1
  $MKW wbfs B.wbfs g.iso
  rm g.iso
  run_wii -n < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "DRY-RUN: Zipped GC.zip -> Zipped GC.rvz  [gamecube" && assert has_output "DRY-RUN: Wd.iso -> Wd.rvz  [wii" &&
    assert has_output "DRY-RUN: B.wbfs -> B.rvz  [wbfs" && assert [ -f "Zipped GC.zip" ] || exit
  rm Wd.iso B.wbfs
  run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Zipped GC.rvz" ] && assert [ ! -e "Zipped GC.zip" ] && assert no_leftovers && ok
}

sel wii_gcz_input && {
  t wii_gcz_input
  $MKW gc Q.iso 16
  dolphin-tool convert -i Q.iso -o Q.gcz -f gcz -b 16384 > /dev/null 2>&1
  rm Q.iso
  run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Q.rvz ] && assert [ ! -e Q.gcz ] && assert has_output "cross-checking" && assert no_leftovers && ok
}

sel wii_interrupt && {
  t wii_interrupt
  $MKW gc Big.iso 8
  mkdir shim
  printf '#!%s\nif [ "$1" = convert ]; then sleep 20 & wait $!; fi\nexec "$REAL_DOLPHIN" "$@"\n' "$SHIM_BASH" > shim/dolphin-tool
  chmod +x shim/dolphin-tool
  set -m
  PATH="$PWD/shim:$PATH" "$WII" > out.txt 2>&1 < /dev/null &
  pid=$!
  set +m
  sleep 2
  kill -INT -- "-$pid"
  wait "$pid"
  RC=$?
  assert [ "$RC" = 130 ] && assert [ -f Big.iso ] && assert [ ! -e Big.rvz ] && assert [ ! -e Big.rvz.part ] && assert no_leftovers && ok
}

[[ -z $OPEN ]] || {
  FAIL=$((FAIL + 1))
  printf '  FAIL %s: test ended without a verdict\n' "$OPEN"
}
# ---------------------------------------------------------------- output layout
# Rule: no empty line inside one item's block; exactly one empty line between items and
# before the summary. Checked on a real pty (progress lines, \r) and in plain (non-TTY) mode.
layout_ok() { # $1 file with the console output (CR-stripped)
  awk 'BEGIN { prev="<start>" }
    /^\[[^]]*\] \[[0-9]+\/[0-9]+\] / { if (n>0 && prev!="") bad="no blank before item " $0; n++ }
    /^\[[^]]*\] === (done|m3u)/ { if (prev!="") bad="no blank before summary" }
    /^$/ { if (prev=="") bad="two consecutive blank lines"; blanks++ }
    { if ($0!="" && prev=="" && !($0 ~ /^\[[^]]*\] (\[[0-9]+\/|=== done|=== m3u)/)) bad="blank line inside an item block before: " $0; prev=$0 }
    END { if (bad!="") { print bad; exit 1 } }' "$1"
}
sel layout_ps2_tty && {
  t layout_ps2_tty
  $MK dvd A.iso 300
  $MK cd B.iso 200 2
  $MK dvd C.iso 100
  : > C.chd
  script -qec "$SCRIPT" /dev/null < /dev/null | sed 's/\r*$//' | tr '\r' '\n' | grep -v '^Compressing, \|^Verifying, ' > tty.txt
  RC=${PIPESTATUS[0]}
  assert [ -f A.chd ] && assert [ -f B.chd ] && assert grep -q '^\[.*\] \[3/3\] C.iso' tty.txt && assert layout_ok tty.txt && ok
}

sel layout_ps2_plain && {
  t layout_ps2_plain
  $MK dvd A.iso 100
  $MK junk Bad.iso 4096
  $MK dvd C.iso 100
  run_script < /dev/null
  assert [ "$RC" = 1 ] && assert layout_ok out.txt && assert layout_ok compressman.log && ok
}

sel layout_tool_dies_midline && {
  t layout_tool_dies_midline
  # a converter that prints progress without a trailing newline and then fails
  # printf writes the resolved shebang; the quoted heredoc appends the body with
  # $REAL_CHDMAN left literal for the shim itself to expand.
  mkdir shim
  printf '#!%s\n' "$SHIM_BASH" > shim/chdman
  cat >> shim/chdman << 'SHIM'
if [ "$1" = createdvd ]; then printf 'Compressing, 12.0%% complete...\r'; exit 1; fi
exec "$REAL_CHDMAN" "$@"
SHIM
  chmod +x shim/chdman
  $MK dvd A.iso 100
  $MK dvd B.iso 100
  PATH="$PWD/shim:$PATH" script -qec "$SCRIPT" /dev/null < /dev/null | sed 's/\r*$//' | tr '\r' '\n' > tty.txt
  assert grep -q '^\[.*\] ERROR: chdman createdvd failed' tty.txt && assert layout_ok tty.txt && assert [ -f A.iso ] && ok
}

sel layout_wii && {
  t layout_wii
  $MKW gc A.iso 8
  $MKW gc B.iso 8
  printf 'CISO' > K.iso
  head -c 4096 /dev/zero >> K.iso
  script -qec "$WII" /dev/null < /dev/null | sed 's/\r$//' > tty.txt
  assert [ -f A.rvz ] && assert [ -f B.rvz ] && assert layout_ok tty.txt || exit
  $MKW gc D.iso 8
  run_wii < /dev/null
  assert layout_ok out.txt && ok
}

# ---------------------------------------------------------------- gamecube (routes through the wii path)
sel gc_basic && {
  t gc_basic
  $MKW gc "Metroid Prime (USA).iso" 8
  $MKW gc "Zelda.gcm" 8
  $MKW gc z.iso 8
  zip -q "Zipped.zip" z.iso && rm z.iso
  run_gc < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Metroid Prime (USA).rvz" ] && assert [ -f Zelda.rvz ] && assert [ -f Zipped.rvz ] &&
    assert [ ! -e "Metroid Prime (USA).iso" ] && assert [ ! -e Zelda.gcm ] && assert [ ! -e Zipped.zip ] &&
    assert has_output "console=gamecube" && assert has_output "3 ok, 0 failed" && assert [ "$(grep -c 'in a --console' out.txt)" = 0 ] &&
    assert rvz_ok Zelda.rvz && assert no_leftovers && ok
}

sel gc_alias_and_dry_run && {
  t gc_alias_and_dry_run
  $MKW gc G.iso 8
  "${COMPRESSMAN:-$HERE/../../tools/compressman.sh}" --console gc -n > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert has_output "console=gamecube" && assert has_output "DRY-RUN: G.iso -> G.rvz  [gamecube" && assert [ -f G.iso ] && ok
}

sel gc_platform_mismatch_warns && {
  t gc_platform_mismatch_warns
  # a Wii disc in a gamecube run: converted, but reported; and the other direction
  $MKW wii W.iso 8
  WII_ALLOW_PROBLEMS=1 run_gc < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f W.rvz ] && assert has_output "W.iso is a wii disc in a --console gamecube run (converted anyway)" || exit
  $MKW gc C.iso 8
  run_wii < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f C.rvz ] && assert has_output "C.iso is a gamecube disc in a --console wii run (converted anyway)" && ok
}

sel gc_emulator_hint && {
  t gc_emulator_hint
  $MKW gc H.iso 8
  run_gc --emulator dolphin < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f H.rvz ] || exit
  $MKW gc I.iso 8
  run_gc --emulator pcsx2 < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "not a gamecube emulator" && assert [ -f I.iso ] && ok
}

sel gc_layout && {
  t gc_layout
  $MKW gc A.iso 8
  $MKW gc B.iso 8
  run_gc < /dev/null
  assert [ "$RC" = 0 ] && assert layout_ok out.txt && ok
}

# ---------------------------------------------------------------- ps1
sel ps1_cue_multitrack && {
  t ps1_cue_multitrack
  mk_ps1_set "Final Fantasy VII (USA) (Disc 1)"
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Final Fantasy VII (USA) (Disc 1).chd" ] && assert [ ! -e "Final Fantasy VII (USA) (Disc 1).cue" ] &&
    assert [ ! -e "Final Fantasy VII (USA) (Disc 1) (Track 1).bin" ] && assert [ ! -e "Final Fantasy VII (USA) (Disc 1) (Track 2).bin" ] &&
    assert [ "$(chdman info -v -i "Final Fantasy VII (USA) (Disc 1).chd" | grep -c 'TRACK:')" = 2 ] && assert has_output "codecs cdzs,cdfl" &&
    assert has_output "console=ps1" && assert has_output "1 candidate item" && assert no_leftovers && ok
}

sel ps1_iso_forced_cd && {
  t ps1_iso_forced_cd
  $MK dvd "Data Only.iso" 200
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(chd_kind "Data Only.chd")" = cd ] && assert [ "$(chd_track "Data Only.chd")" = TYPE:MODE1 ] && assert [ ! -e "Data Only.iso" ] && assert no_leftovers && ok
}

sel ps1_sbi_sidecar && {
  t ps1_sbi_sidecar
  mk_ps1_set "Lib (Europe)"
  echo sbi > "Lib (Europe).sbi"
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Lib (Europe).chd" ] && assert [ -f "Lib (Europe).sbi" ] && assert no_leftovers || exit
  mkdir Sub
  (cd Sub && mk_ps1_set "Nested (Europe)" && echo sbi2 > "Nested (Europe).sbi")
  run_ps1 -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Nested (Europe).chd" ] && assert [ -f "Nested (Europe).sbi" ] && assert [ ! -e Sub ] && assert has_output "moved sidecar: Nested (Europe).sbi" || exit
  mkdir K
  (cd K && mk_ps1_set "Keep (Europe)" && echo sbi3 > "Keep (Europe).sbi")
  run_ps1 -r --flatten -k < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Keep (Europe).chd" ] && assert [ -f "Keep (Europe).sbi" ] && assert [ -f "K/Keep (Europe).sbi" ] && assert [ -f "K/Keep (Europe).cue" ] && ok
}

sel ps1_sbi_follows_collision_rename && {
  t ps1_sbi_follows_collision_rename
  # a lifted PS1 disc renamed to "(1)" by a collision must bring its .sbi along under the NEW name
  mk_ps1_set "Col (Europe)"
  echo top > "Col (Europe).sbi"
  mkdir Sub
  (cd Sub && mk_ps1_set "Col (Europe)" && echo nested > "Col (Europe).sbi")
  run_ps1 -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Col (Europe).chd" ] && assert [ -f "Col (Europe) (1).chd" ] &&
    assert [ -f "Col (Europe).sbi" ] && assert [ "$(cat "Col (Europe).sbi")" = top ] &&
    assert [ -f "Col (Europe) (1).sbi" ] && assert [ "$(cat "Col (Europe) (1).sbi")" = nested ] &&
    assert [ ! -e Sub ] && ok
}

sel ps1_sbi_in_archive && {
  t ps1_sbi_in_archive
  mk_ps1_set "Z (Europe)"
  echo sbi > "Z (Europe).sbi"
  zip -q "Z (Europe).zip" "Z (Europe)"*.bin "Z (Europe)".cue "Z (Europe)".sbi && rm "Z (Europe)"*.bin "Z (Europe)".cue "Z (Europe)".sbi
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Z (Europe).chd" ] && assert [ -f "Z (Europe).sbi" ] && assert [ "$(cat "Z (Europe).sbi")" = sbi ] && assert [ ! -e "Z (Europe).zip" ] && assert has_output "placed sidecar" && assert no_leftovers && ok
}

sel ps1_clonecd_alcohol_kept && {
  t ps1_clonecd_alcohol_kept
  $MK cd "C.img" 200 2
  echo ccd > C.ccd
  echo sub > C.sub
  $MK cd "A.mdf" 100 2
  echo mds > A.mds
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f C.img ] && assert [ -f C.ccd ] && assert [ -f C.sub ] && assert [ ! -e C.chd ] && assert [ -f A.mdf ] && assert [ ! -e A.chd ] &&
    assert has_output "KEPT (CloneCD set" && assert has_output "KEPT (Alcohol" && assert has_output "0 ok, 0 failed, 0 skipped, 2 kept" && assert has_output "2 candidate item" && ok
}

sel ps1_pbp_ecm_kept && {
  t ps1_pbp_ecm_kept
  head -c 4096 /dev/urandom > "E.pbp"
  head -c 4096 /dev/urandom > "G.bin.ecm"
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f E.pbp ] && assert [ -f G.bin.ecm ] && assert has_output "2 kept" && ok
}

sel ps1_emulator_hint && {
  t ps1_emulator_hint
  mk_ps1_set "D"
  run_ps1 --emulator DuckStation < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f D.chd ] || exit
  mk_ps1_set "N"
  run_ps1 --emulator nethersx2 < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "not a ps1 emulator" && assert [ -f N.cue ] && ok
}

sel ps1_layout && {
  t ps1_layout
  mk_ps1_set "A"
  mk_ps1_set "B"
  echo ccd > K.ccd
  $MK cd K.img 50 2
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert layout_ok out.txt && ok
}

# ---------------------------------------------------------------- --m3u
sel m3u_ps1_set && {
  t m3u_ps1_set
  mk_ps1_set "Final Fantasy VII (USA) (Disc 1)"
  mk_ps1_set "Final Fantasy VII (USA) (Disc 3)"
  mk_ps1_set "Final Fantasy VII (USA) (Disc 2)"
  echo sbi > "Final Fantasy VII (USA) (Disc 2).sbi"
  mk_ps1_set "Single (USA)"
  run_ps1 --m3u < /dev/null
  g="Final Fantasy VII (USA)"
  assert [ "$RC" = 0 ] && assert [ -d "$g" ] && assert [ -f "$g/$g (Disc 1).chd" ] && assert [ -f "$g/$g (Disc 2).chd" ] && assert [ -f "$g/$g (Disc 3).chd" ] &&
    assert [ -f "$g/$g (Disc 2).sbi" ] && assert [ -f "$g/$g.m3u" ] && assert [ ! -e "$g (Disc 1).chd" ] && assert [ -f "Single (USA).chd" ] &&
    assert [ "$(cat "$g/$g.m3u")" = "$(printf '%s\n%s\n%s' "$g (Disc 1).chd" "$g (Disc 2).chd" "$g (Disc 3).chd")" ] &&
    assert has_output "playlist: $g/$g.m3u (3 disc(s))" && assert layout_ok out.txt && assert no_leftovers && ok
}

sel m3u_ps2_redump_subtitles && {
  t m3u_ps2_redump_subtitles
  # Redump puts per-disc subtitles after the token; they must still form one set, ordered by disc number
  $MK dvd "Metal Gear Solid 3 - Subsistence (USA) (En,Es) (Disc 3) (Existence Disc) (Limited Edition).iso" 40
  $MK dvd "Metal Gear Solid 3 - Subsistence (USA) (En,Es) (Disc 1) (Subsistence Disc).iso" 40
  $MK dvd "Metal Gear Solid 3 - Subsistence (USA) (En,Es) (Disc 2) (Persistence Disc).iso" 40
  run_script --m3u < /dev/null
  g="Metal Gear Solid 3 - Subsistence (USA) (En,Es)"
  assert [ "$RC" = 0 ] && assert [ -f "$g/$g.m3u" ] && assert [ "$(sed -n 1p "$g/$g.m3u")" = "$g (Disc 1) (Subsistence Disc).chd" ] &&
    assert [ "$(sed -n 3p "$g/$g.m3u")" = "$g (Disc 3) (Existence Disc) (Limited Edition).chd" ] && assert [ "$(grep -c . "$g/$g.m3u")" = 3 ] && ok
}

sel m3u_adopts_existing_and_idempotent && {
  t m3u_adopts_existing_and_idempotent
  # disc 1 converted earlier without --m3u; disc 2 arrives now; then a third run with nothing to do
  $MK dvd "G (USA) (Disc 1).iso" 40
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "G (USA) (Disc 1).chd" ] || exit
  $MK dvd "G (USA) (Disc 2).iso" 40
  run_script --m3u < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "G (USA)/G (USA) (Disc 1).chd" ] && assert [ -f "G (USA)/G (USA) (Disc 2).chd" ] && assert has_output "grouped: G (USA) (Disc 1).chd" || exit
  m1=$(cat "G (USA)/G (USA).m3u")
  run_script --m3u < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "nothing to do" && assert [ "$(cat "G (USA)/G (USA).m3u")" = "$m1" ] && assert has_output "m3u: 1 set(s), 0 file(s) moved, 0 error(s)" && ok
}

sel m3u_no_reconvert_grouped && {
  t m3u_no_reconvert_grouped
  # a source kept with -k whose output is already in the game folder must be skipped, not converted again
  $MK dvd "H (Disc 1).iso" 40
  run_script --m3u -k < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "H/H (Disc 1).chd" ] || exit
  run_script --m3u -k < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "SKIP (output exists): H (Disc 1).iso" && assert [ ! -e "H (Disc 1).chd" ] && ok
}

sel m3u_tokens_and_flatten && {
  t m3u_tokens_and_flatten
  mkdir -p Sub/deeper
  $MK dvd "Sub/T (CD 1 of 2).iso" 30
  $MK dvd "Sub/deeper/T (CD 2 of 2).iso" 30
  $MK dvd "U (Disk A).iso" 30
  $MK dvd "U (Disk B).iso" 30
  run_script -r --flatten --m3u < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "T/T (CD 1 of 2).chd" ] && assert [ -f "T/T (CD 2 of 2).chd" ] && assert [ "$(grep -c . T/T.m3u)" = 2 ] &&
    assert [ "$(sed -n 1p U/U.m3u)" = "U (Disk A).chd" ] && assert [ "$(sed -n 2p U/U.m3u)" = "U (Disk B).chd" ] && assert [ ! -e Sub ] && ok
}

sel m3u_dry_run_and_refusals && {
  t m3u_dry_run_and_refusals
  $MK dvd "V (Disc 1).iso" 30
  $MK dvd "V (Disc 2).iso" 30
  run_script --m3u -n < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "sets that would be grouped" && assert [ ! -e V ] && assert [ -f "V (Disc 1).iso" ] || exit
  $MKW gc W.iso 8
  run_wii --m3u < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "not applicable" && assert [ -f W.iso ] || exit
  run_gc --m3u < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "not applicable" && ok
}

sel m3u_folder_name_collision && {
  t m3u_folder_name_collision
  $MK dvd "X (Disc 1).iso" 30
  : > X
  run_script --m3u < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f "X (Disc 1).chd" ] && assert has_output "a file with that name exists" && assert has_output "1 error(s) while grouping" && ok
}

# ---------------------------------------------------------------- saturn
sel saturn_cue_multitrack && {
  t saturn_cue_multitrack
  mk_sat_set "Panzer Dragoon Saga (USA) (Disc 1)"
  run_sat < /dev/null
  g="Panzer Dragoon Saga (USA) (Disc 1)"
  assert [ "$RC" = 0 ] && assert [ -f "$g.chd" ] && assert [ ! -e "$g.cue" ] && assert [ ! -e "$g (Track 1).bin" ] &&
    assert [ "$(chdman info -v -i "$g.chd" | grep -c 'TRACK:')" = 2 ] && assert [ "$(chd_track "$g.chd")" = TYPE:MODE1_RAW ] &&
    assert has_output "console=saturn" && assert [ "$(grep -c 'in a --console' out.txt)" = 0 ] && assert no_leftovers && ok
}

sel saturn_platform_mismatch && {
  t saturn_platform_mismatch
  $MK cd "P.bin" 100 2 "" "PLAYSTATION"
  run_sat < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f P.chd ] && assert has_output "P.bin is a playstation disc in a --console saturn run (converted anyway)" || exit
  mk_sat_set "S"
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f S.chd ] && assert has_output "S.cue is a saturn disc in a --console ps1 run (converted anyway)" || exit
  $MK cd "Q.bin" 100 2 "" "PLAYSTATION"
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(grep -c 'in a --console' out.txt)" = 0 ] && ok
}

sel saturn_m3u_and_emulator && {
  t saturn_m3u_and_emulator
  mk_sat_set "G (Disc 1)"
  mk_sat_set "G (Disc 2)"
  run_sat --m3u --emulator beetle-saturn < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "G/G.m3u" ] && assert [ "$(grep -c . G/G.m3u)" = 2 ] || exit
  mk_sat_set "H"
  run_sat --emulator flycast < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "not a saturn emulator" && ok
}

# ---------------------------------------------------------------- dreamcast
sel dc_gdi && {
  t dc_gdi
  mk_gdi "Sonic Adventure (USA)"
  run_dc < /dev/null
  g="Sonic Adventure (USA)"
  assert [ "$RC" = 0 ] && assert [ -f "$g.chd" ] && assert [ ! -e "$g.gdi" ] && assert [ ! -e "$g (Track 2).raw" ] && assert [ ! -e "$g (Track 3).bin" ] &&
    assert [ "$(chd_frames "$g.chd")" = 900 ] && assert [ "$(chd_pad "$g.chd")" = PAD:44500 ] && assert has_output "1 candidate item" &&
    assert [ "$(grep -c 'in a --console' out.txt)" = 0 ] && assert no_leftovers && ok
}

sel dc_gdi_in_archive_and_gap && {
  t dc_gdi_in_archive_and_gap
  mk_gdi "Z"
  zip -q Z.zip Z.gdi "Z (Track 1).bin" "Z (Track 2).raw" "Z (Track 3).bin" && rm Z.gdi Z*.bin Z*.raw
  run_dc < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Z.chd ] && assert [ ! -e Z.zip ] && assert [ "$(chd_frames Z.chd)" = 900 ] || exit
  mk_gdi "M"
  rm "M (Track 3).bin"
  run_dc < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f M.gdi ] && assert [ -f "M (Track 1).bin" ] && assert has_output "references a missing file" && ok
}

sel dc_redump_cue_and_plain_cue_warning && {
  t dc_redump_cue_and_plain_cue_warning
  mk_dc_redump "Shenmue (USA) (Disc 1)"
  run_dc < /dev/null
  g="Shenmue (USA) (Disc 1)"
  assert [ "$RC" = 0 ] && assert [ -f "$g.chd" ] && assert [ "$(chd_pad "$g.chd")" = PAD:44500 ] && assert [ "$(chd_frames "$g.chd")" = 900 ] &&
    assert [ "$(grep -c 'no "REM HIGH-DENSITY' out.txt)" = 0 ] || exit
  mk_ps1_set "MilCD"
  run_dc < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f MilCD.chd ] && assert has_output 'no "REM HIGH-DENSITY AREA" marker' && ok
}

sel dc_cdi_kept_alias_emulator && {
  t dc_cdi_kept_alias_emulator
  head -c 8192 /dev/urandom > "Selfboot.cdi"
  $MK cd "B.bin" 100 1 "SEGA SEGAKATANA "
  "${COMPRESSMAN:-$HERE/../../tools/compressman.sh}" --console dc --emulator flycast > out.txt 2>&1
  RC=$?
  assert [ "$RC" = 0 ] && assert [ -f Selfboot.cdi ] && assert [ -f B.chd ] && assert has_output "console=dreamcast" && assert has_output "KEPT (cdi" && assert has_output "1 ok, 0 failed, 0 skipped, 1 kept" || exit
  $MK cd "C.bin" 100 1
  run_dc --emulator duckstation < /dev/null
  assert [ "$RC" = 2 ] && assert has_output "not a dreamcast emulator" && ok
}

sel dc_dry_run_and_layout && {
  t dc_dry_run_and_layout
  mk_gdi "A"
  mk_dc_redump "B"
  run_dc -n < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "DRY-RUN: A.gdi (+3 file(s)) -> A.chd  [gd-rom (gdi)" && assert has_output "DRY-RUN: B.cue (+3 file(s)) -> B.chd  [gd-rom (redump cue)" && assert [ -f A.gdi ] || exit
  run_dc < /dev/null
  assert [ "$RC" = 0 ] && assert layout_ok out.txt && ok
}

# ---------------------------------------------------------------- nothing lost: sidecars, sheets, order
sel arc_sidecar_other_name && {
  t arc_sidecar_other_name
  # the .sbi of an archive follows the CHD whatever it is called, or deleting the archive loses it
  mk_ps1_set "Lib"
  echo sbi-data > "LIB.SBI"
  zip -q "Lib (Europe).zip" Lib* LIB.SBI && rm Lib\ \(Track* Lib.cue LIB.SBI
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ ! -e "Lib (Europe).zip" ] && assert [ "$(cat "Lib (Europe).sbi")" = sbi-data ] && ok
}

sel arc_sidecar_conflict_keeps_archive && {
  t arc_sidecar_conflict_keeps_archive
  mk_ps1_set "Lib"
  echo inside > "Lib.sbi"
  zip -q "Lib.zip" Lib*
  rm Lib\ \(Track* Lib.cue
  echo outside > "Lib.sbi"
  run_ps1 < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f Lib.zip ] && assert [ "$(cat Lib.sbi)" = outside ] && assert has_output "already exists with different content" || exit
  rm -f Lib.chd
  echo inside > "Lib.sbi" # the same data beside the archive is no conflict
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ ! -e Lib.zip ] && assert [ "$(cat Lib.sbi)" = inside ] && ok
}

sel auto_dreamcast_sheets && {
  t auto_dreamcast_sheets
  # the Dreamcast id is on track 3: the sheet is routed by any of its tracks, and no track alone
  mk_gdi "G"
  mk_dc_redump "R"
  run_con auto < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f G.chd ] && assert [ -f R.chd ] && assert [ "$(ls -- *.chd | wc -l)" = 2 ] &&
    assert [ ! -e G.gdi ] && assert [ ! -e R.cue ] && assert has_output "2 ok, 0 failed" && ok
}

sel auto_clonecd_kept && {
  t auto_clonecd_kept
  mk_psx "C" ps1
  rm -f C.cue && mv C.bin C.img
  echo ccd > C.ccd
  echo sub > C.sub
  mk_psx "D" ps1
  rm -f D.cue && mv D.bin D.mdf
  echo mds > D.mds
  run_con auto < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f C.img ] && assert [ ! -e C.chd ] && assert [ -f D.mdf ] && assert has_output "KEPT (CloneCD set" && ok
}

sel clonecd_any_case_any_console && {
  t clonecd_any_case_any_console
  for con in ps1 ps2 saturn; do
    $MK cd "C.IMG" 300 1
    echo ccd > C.CCD
    echo sub > C.SUB
    run_con "$con" < /dev/null
    assert [ "$RC" = 0 ] && assert [ -f C.IMG ] && assert [ ! -e C.chd ] && assert has_output "KEPT (CloneCD set" || exit
  done
  ok
}

sel foreign_sheet_tracks_kept && {
  t foreign_sheet_tracks_kept
  # a .gdi set in the wrong --console: its tracks are not loose images
  mk_gdi "G"
  run_sat < /dev/null
  assert [ -f "G (Track 1).bin" ] && assert [ -f "G (Track 3).bin" ] && assert [ "$(ls -- *.chd 2> /dev/null | wc -l)" = 0 ] && ok
}

sel broken_cue_protects_tracks && {
  t broken_cue_protects_tracks
  mk_ps1_set "Case"
  mv "Case (Track 1).bin" "Case (TRACK 1).bin"
  mk_ps1_set "Bom"
  { printf '\xef\xbb\xbf' && cat Bom.cue; } > x && mv x Bom.cue
  mk_ps1_set "Gone" # the sheet names files that were renamed since
  mv "Gone (Track 1).bin" "Gone [t1].bin"
  run_ps1 < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f "Case (TRACK 1).bin" ] && assert [ -f "Gone [t1].bin" ] &&
    assert [ -z "$(find . -name "*Track*.chd")" ] && assert [ ! -e "Gone [t1].chd" ] || exit
  # the BOM set is either converted whole or left whole
  assert [ -f Bom.chd -o -f "Bom (Track 1).bin" ] && assert [ ! -e "Bom (Track 1).chd" ] && ok
}

sel auto_force_cd_does_not_leak && {
  t auto_force_cd_does_not_leak
  mk_psx "A1" ps1
  mk_psx "B2" ps2
  run_con auto < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(chd_kind A1.chd)" = cd ] && assert [ "$(chd_kind B2.chd)" = dvd ] && ok
}

sel auto_m3u_skips_consoles_without && {
  t auto_m3u_skips_consoles_without
  $MKW gc G.iso 8
  mk_psx "Z (Disc 1)" ps1
  mk_psx "Z (Disc 2)" ps1
  $MKROM gb "T.gb"
  $MKW gc "Q (Disc 1).iso" 8
  run_con auto --m3u -n < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "Z/  <- " && assert no_output "Q/  <- " || exit
  WII_ALLOW_PROBLEMS=1 run_con auto --m3u < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f G.rvz ] && assert [ -f Z/Z.m3u ] && assert [ -f T.zip ] && ok
}

sel auto_path_file_and_newline && {
  t auto_path_file_and_newline
  mk_psx "S" ps1
  run_con auto --path S.bin < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f S.chd ] && assert [ ! -e S.cue ] && assert has_output "referenced by" || exit
  $MKROM gb $'two\nlines.gb'
  run_con auto < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f $'two\nlines.zip' ] && ok
}

sel flatten_duplicate_needs_good_output && {
  t flatten_duplicate_needs_good_output
  # the .src record says "same source", but the output has rotted: the last good copy stays
  mkdir S T2
  $MK dvd "S/Twin.iso" 40
  cp S/Twin.iso T2/Twin.iso
  run_script -r --flatten --path . < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "1 duplicate(s) removed" || exit
  mkdir S
  cp "$SB/Twin.chd" x.keep
  chdman extractdvd -i Twin.chd -o S/Twin.iso > /dev/null 2>&1
  size=$(stat -c %s Twin.chd)
  dd if=/dev/zero of=Twin.chd bs=1 seek=$((size - 400)) count=200 conv=notrunc status=none
  run_script -r --flatten < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f S/Twin.iso ] && ok
}

sel dry_run_sees_planned_outputs && {
  t dry_run_sees_planned_outputs
  # nothing exists yet, so only the plan itself can show the collisions
  mkdir A B C
  $MK dvd "A/Twin.iso" 40
  cp A/Twin.iso B/Twin.iso
  $MK dvd "C/Twin.iso" 30
  run_script -r --flatten -n < /dev/null
  assert [ "$RC" = 0 ] && assert has_output "DUPLICATE" && assert has_output "writing Twin (1).chd" && assert [ -f B/Twin.iso ] &&
    assert no_output "source removed" && ok
}

sel gapped_cue_is_counted && {
  t gapped_cue_is_counted
  # PREGAP and POSTGAP are in no file and not in the CHD's FRAMES, so the count still applies
  mk_ps1_set "Gap"
  sed -i 's/    INDEX 00 00:00:00/    PREGAP 00:02:00/; s/    INDEX 01 00:02:00/    INDEX 01 00:00:00\n    POSTGAP 00:01:00/' Gap.cue
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Gap.chd ] && assert no_output "check skipped" && ok
}

sel sheet_deleted_last && {
  t sheet_deleted_last
  # interrupted between two deletions, the sheet must still be there to own what is left
  mk_ps1_set "O"
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(grep 'deleted:' out.txt | tail -n1 | sed 's/.*deleted: //')" = O.cue ] && ok
}

sel decompress_name_with_brackets && {
  t decompress_name_with_brackets
  mk_ps1_set "Game [!]"
  run_ps1 < /dev/null
  assert [ -f "Game [!].chd" ] || exit
  run_ps1 --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "Game [!].cue" ] && assert [ ! -e "Game [!].chd" ] && ok
}

sel decompress_gdrom_roundtrip && {
  t decompress_gdrom_roundtrip
  mk_gdi "G D"
  sha1sum G\ D\ * | cut -c1-40 > before
  run_dc < /dev/null
  assert [ -f "G D.chd" ] || exit
  run_dc --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f "G D.gdi" ] && assert [ ! -e "G D.chd" ] || exit
  sha1sum "G D01.bin" "G D02.raw" "G D03.bin" | cut -c1-40 > after
  assert cmp before after || exit
  run_dc < /dev/null # and its own output is a set the forward flow takes
  assert [ "$RC" = 0 ] && assert [ -f "G D.chd" ] && assert no_leftovers && ok
}

sel decompress_rvz_refuses_problems && {
  t decompress_rvz_refuses_problems
  $MKW wii W.iso 8
  sha1sum W.iso | cut -c1-40 > before
  WII_ALLOW_PROBLEMS=1 run_wii < /dev/null
  assert [ -f W.rvz ] || exit
  run_wii --decompress < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f W.rvz ] && assert [ ! -e W.iso ] && assert has_output "High-severity" || exit
  WII_ALLOW_PROBLEMS=1 run_wii --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ ! -e W.rvz ] && assert has_output "cross-checking SHA-1" &&
    assert [ "$(sha1sum W.iso | cut -c1-40)" = "$(cat before)" ] && ok
}

sel flatten_failed_archive_is_no_duplicate && {
  t flatten_failed_archive_is_no_duplicate
  # an archive kept for its .sbi must not count as "already converted" on the next run
  mkdir a
  (cd a && mk_ps1_set "G" && echo inside > G.sbi && zip -q G.zip G* && rm G\ * G.cue G.sbi)
  echo outside > G.sbi
  run_ps1 -r --flatten < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f a/G.zip ] || exit
  assert [ ! -e G.chd ] || exit
  run_ps1 -r --flatten < /dev/null
  assert [ "$RC" = 1 ] && assert [ "$(cat G.sbi)" = outside ] && assert [ -f a/G.zip ] && ok
}

sel sheet_paths_own_their_tracks && {
  t sheet_paths_own_their_tracks
  mkdir tracks
  (cd tracks && mk_ps1_set "Game")
  sed 's#FILE "#FILE "tracks/#' tracks/Game.cue > Game.cue
  sed 's#FILE "#FILE ".\\tracks\\#' tracks/Game.cue > Win.cue
  rm tracks/Game.cue
  run_ps1 -r < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f "tracks/Game (Track 1).bin" ] && assert [ -z "$(find . -name '*.chd')" ] && ok
}

sel iso_beside_a_lone_sheet && {
  t iso_beside_a_lone_sheet
  # burning tools leave an .mds beside an .iso; and a UMD dump can have a cue
  $MK dvd "Game.iso" 60
  echo mds > Game.mds
  run_script < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Game.chd ] || exit
  for con in psp auto; do
    $MK dvd "U$con.iso" 60 "PSP GAME"
    printf 'FILE "U%s.iso" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\n' "$con" > "U$con.cue"
    run_con "$con" < /dev/null
    assert [ "$RC" = 0 ] && assert [ -f "U$con.chd" ] || exit
  done
  $MKW gc "N.iso" 8
  printf 'FILE "N.iso" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\n' > N.cue
  run_con auto < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f N.rvz ] && ok
}

sel broken_sheet_claims_its_own_name_only && {
  t broken_sheet_claims_its_own_name_only
  $MK dvd "FIFA 2003.iso" 60
  printf 'FILE "gone.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' > FIFA.cue
  run_script < /dev/null
  mkdir Soundtracks && $MK dvd "Soundtracks/FIFA 2004.iso" 60 && cp FIFA.cue Soundtracks/
  run_script -r < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f "FIFA 2003.chd" ] && assert [ -f "Soundtracks/FIFA 2004.chd" ] || exit
  mk_ps1_set "FIFA 2005" && rm "FIFA 2005.cue" "FIFA 2005 (Track 2).bin" && mv "FIFA 2005 (Track 1).bin" "FIFA 2005.bin"
  run_ps1 < /dev/null
  assert [ -f "FIFA 2005.chd" ] && ok
}

sel path_of_a_foreign_track_dies && {
  t path_of_a_foreign_track_dies
  mk_gdi "G"
  run_con saturn -p "G (Track 1).bin" < /dev/null
  assert [ "$RC" != 0 ] && assert has_output "belongs to G.gdi" && assert [ -f "G (Track 1).bin" ] && ok
}

sel shared_tracks_kept && {
  t shared_tracks_kept
  mk_gdi "Game"
  printf 'FILE "Game (Track 1).bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' > Data.cue
  run_dc < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f Game.chd ] && assert [ -f Data.chd ] && assert [ -z "$(find . -name '*.bin' -o -name '*.gdi')" ] &&
    assert has_output "also referenced by" && ok
}

sel odd_cues_own_their_tracks && {
  t odd_cues_own_their_tracks
  mk_ps1_set "Low"
  sed 's/FILE/file/; s/TRACK/track/' Low.cue > lower.cue && rm Low.cue
  mk_ps1_set "Wide"
  python3 -c 'open("wide16.cue","w",encoding="utf-16").write(open("Wide.cue").read())' && rm Wide.cue
  run_ps1 < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f "Low (Track 1).bin" ] && assert [ -f "Wide (Track 1).bin" ] && assert [ -z "$(find . -name '*Track*.chd')" ] && ok
}

sel undeletable_track_keeps_sheet && {
  t undeletable_track_keeps_sheet
  mk_ps1_set "G"
  mkdir shim
  printf '#!%s\ncase "$*" in *"Track 1"*) exit 1 ;; esac\nexec %s "$@"\n' "$SHIM_BASH" "$(command -v rm)" > shim/rm
  chmod +x shim/rm
  PATH="$PWD/shim:$PATH" "$PS1" > out.txt 2>&1 < /dev/null
  RC=$?
  assert [ "$RC" = 1 ] && assert [ -f G.cue ] && assert [ -f "G (Track 1).bin" ] && ok
}

sel decompress_old_cd_metadata && {
  t decompress_old_cd_metadata
  # CHCD, the tag of early MAME versions: chdman info prints no frame counts for it
  mk_ps1_set "Old"
  chdman createcd -c none -i Old.cue -o Old.chd > /dev/null 2>&1
  python3 - << 'PY'
import struct
rows=[(6,2,2352,0,300,0),(7,2,2352,0,120,0)]
open("old.meta","wb").write(struct.pack(">I",2)+b"".join(struct.pack(">6I",*r) for r in rows)+bytes(24*97))
PY
  chdman delmeta -i Old.chd -t CHT2 -ix 0 > /dev/null 2>&1
  chdman delmeta -i Old.chd -t CHT2 -ix 0 > /dev/null 2>&1 || chdman delmeta -i Old.chd -t CHT2 -ix 1 > /dev/null 2>&1
  chdman addmeta -i Old.chd -t CHCD -vf old.meta > /dev/null 2>&1
  assert [ "$(chdman info -i Old.chd | grep -c "Tag='CHCD'")" = 1 ] || exit
  mv Old.chd New.chd
  run_ps1 --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -s New.bin ] && assert [ ! -e New.chd ] && ok
}

# chdman makes no track of a FILE without one, and reads an unknown type as it likes: with no
# frames to count, nothing shows that the CHD holds the bins.
sel uncountable_cue_keeps_sources && {
  t uncountable_cue_keeps_sources
  $MK cd "g1.bin" 300 2
  head -c 235200 /dev/urandom > g2.bin
  printf 'FILE "g1.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\nFILE "g2.bin" BINARY\n' > G.cue
  run_ps1 < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f G.chd ] && assert [ -f g1.bin ] && assert [ -f g2.bin ] && assert [ -f G.cue ] &&
    assert has_output "sources kept" && ok
}

# Under --flatten the record that says "converted" must neither let the next run delete the sources nor
# make it convert them again.
sel uncountable_cue_flattens_once && {
  t uncountable_cue_flattens_once
  mkdir sub
  $MK cd "sub/g1.bin" 300 2
  head -c 235200 /dev/urandom > sub/g2.bin
  echo sbi > sub/G.sbi
  printf 'FILE "g1.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\nFILE "g2.bin" BINARY\n' > sub/G.cue
  run_ps1 -r --flatten < /dev/null
  run_ps1 -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(find . -name '*.chd')" = ./G.chd ] && assert [ -f sub/g2.bin ] && assert [ -f sub/G.cue ] &&
    assert [ -f sub/G.sbi ] && assert [ -f G.sbi ] && ok
}

mk_uncountable() { # $1 directory, $2 stem: a FILE without a TRACK
  mkdir -p "$1"
  $MK cd "$1/$2 a.bin" 100 2
  head -c 235200 /dev/urandom > "$1/$2 b.bin"
  printf 'FILE "%s a.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\nFILE "%s b.bin" BINARY\n' "$2" "$2" > "$1/$2.cue"
}
chds() { find . -name '*.chd' | sort | tr '\n' ,; }

sel uncountable_twins_flatten_once && {
  t uncountable_twins_flatten_once
  mk_uncountable s1 G && mk_uncountable s2 G
  run_ps1 -r --flatten < /dev/null
  run_ps1 -r --flatten < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(chds)" = "./G (1).chd,./G.chd," ] && assert [ -f s1/G.cue ] && assert [ -f s2/G.cue ] && ok
}

sel uncountable_discs_flatten_once && {
  t uncountable_discs_flatten_once
  mk_uncountable s1 "G (Disc 1)" && mk_uncountable s2 "G (Disc 2)"
  run_ps1 -r --flatten --m3u < /dev/null
  run_ps1 -r --flatten --m3u < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(chds)" = "./G/G (Disc 1).chd,./G/G (Disc 2).chd," ] && assert [ -f "s1/G (Disc 1).cue" ] &&
    assert [ "$(wc -l < G/G.m3u)" = 2 ] && ok
}

sel uncountable_chd_flattens_once && {
  t uncountable_chd_flattens_once
  $MK dvd "a.iso" 300
  head -c $((2352 * 100)) /dev/urandom > b.bin
  printf 'FILE "a.iso" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\nFILE "b.bin" BINARY\n  TRACK 02 AUDIO\n    INDEX 01 00:00:00\n' > m.cue
  mkdir s && chdman createcd -c none -i m.cue -o s/M.chd > /dev/null 2>&1
  rm a.iso b.bin m.cue
  run_ps1 -r --flatten --decompress < /dev/null
  run_ps1 -r --flatten --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(find . -name '*.bin')" = ./M.bin ] && assert [ -f s/M.chd ] && ok
}

sel uncountable_chd_stays && {
  t uncountable_chd_stays
  $MK dvd "a.iso" 300
  head -c $((2352 * 100)) /dev/urandom > b.bin
  printf 'FILE "a.iso" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\nFILE "b.bin" BINARY\n  TRACK 02 AUDIO\n    INDEX 01 00:00:00\n' > m.cue
  chdman createcd -c none -i m.cue -o M.chd > /dev/null 2>&1
  rm a.iso b.bin m.cue
  run_ps1 --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -s M.bin ] && assert [ -f M.chd ] && assert has_output "is kept" && ok
}

# In 7z's -o a * is the archive's name, and in unrar's archive a pattern.
sel star_in_archive_name && {
  t star_in_archive_name
  $MK dvd right.iso 1000 && $MK dvd wrong.iso 1200
  7zz a -bso0 "G * x.7z" right.iso && 7zz a -bso0 "G b x.7z" wrong.iso && $MKR "R*.rar" wrong.iso
  rm right.iso wrong.iso
  run_con ps2 -p "G * x.7z" < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(find . -name '*.chd' | wc -l)" = 1 ] && assert [ -f "G b x.7z" ] && assert [ ! -e "G * x.7z" ] || exit
  run_con ps2 -p "R*.rar" < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f "R*.rar" ] && assert has_output "rename the file" && ok
}

# unzip takes an archive's name for a pattern: [a1] is a tag of ROM sets, and matches the a of another.
sel brackets_name_one_archive && {
  t brackets_name_one_archive
  $MK dvd right.iso 1000 && $MK dvd wrong.iso 1200
  zip -q "Game [b1].zip" right.iso && zip -q "Game b.zip" wrong.iso
  right=$(stat -c %s right.iso)
  rm right.iso wrong.iso
  run_con ps2 -p "Game [b1].zip" < /dev/null
  chd=$(find . -name '*.chd')
  assert [ "$RC" = 0 ] && assert [ -f "Game b.zip" ] && assert [ "$(chdman info -i "$chd" | sed -n 's/^Logical size: *\([0-9,]*\) bytes/\1/p' | tr -d ,)" = "$right" ] && ok
}

sel brackets_name_one_archive_back && {
  t brackets_name_one_archive_back
  printf right > "T [a1].gb" && printf wrong > "T a.gb"
  echo "T [a1].gb" | zip -q "T [a1].zip" -@ && zip -q "T a.zip" "T a.gb"
  rm ./*.gb
  run_gb --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(cat "T [a1].gb")" = right ] && assert [ "$(cat "T a.gb")" = wrong ] && ok
}

sel unflushed_output_keeps_source && {
  t unflushed_output_keeps_source
  mk_ps1_set "G"
  mkdir shim
  printf '#!%s\nexit 1\n' "$SHIM_BASH" > shim/sync
  chmod +x shim/sync
  PATH="$PWD/shim:$PATH" "$PS1" > out.txt 2>&1 < /dev/null
  RC=$?
  assert [ "$RC" = 1 ] && assert [ -f G.cue ] && assert [ -f "G (Track 1).bin" ] && assert has_output "could not sync" && ok
}

# chdman reads its keywords in capitals only: a file named in another case is not in the CHD.
sel lower_case_keyword_keeps_bins && {
  t lower_case_keyword_keeps_bins
  $MK cd a.bin 300 2
  head -c 235200 /dev/urandom > b.bin
  printf 'FILE "a.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\nfile "b.bin" BINARY\n  track 02 AUDIO\n    index 01 00:00:00\n' > G.cue
  zip -q Z.zip a.bin b.bin G.cue
  run_ps1 < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f a.bin ] && assert [ -f b.bin ] && assert [ -f G.cue ] && assert [ -f Z.zip ] &&
    assert [ -z "$(chds)" ] && assert has_output "in capitals" && ok
}

# The frames of one bin add up without it, and the layout goes with the cue.
sel lower_case_track_or_gap_is_refused && {
  t lower_case_track_or_gap_is_refused
  $MK cd g.bin 300 2
  $MK cd p.bin 300 2
  printf 'FILE "g.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n  track 02 AUDIO\n    index 01 00:02:00\n' > G.cue
  printf 'FILE "p.bin" BINARY\n  TRACK 01 MODE2/2352\n    Pregap 00:02:00\n    INDEX 01 00:00:00\n' > P.cue
  run_ps1 < /dev/null
  assert [ "$RC" = 1 ] && assert [ -f g.bin ] && assert [ -f p.bin ] && assert [ -f G.cue ] && assert [ -f P.cue ] &&
    assert [ -z "$(chds)" ] && ok
}

# chdman never ends on a sheet of no track.
sel trackless_cue_is_refused && {
  t trackless_cue_is_refused
  $MK cd n.bin 100 2
  printf 'FILE "n.bin" BINARY\n  TRACK 00 AUDIO\n' > N.cue
  printf '#!%s\nexec timeout 20 "%s" "$@"\n' "$SHIM_BASH" "$PS1" > run && chmod +x run
  ./run > out.txt 2>&1 < /dev/null
  RC=$?
  assert [ "$RC" = 1 ] && assert [ -f n.bin ] && assert has_output "no TRACK" && ok
}

sel utf16_cue_is_refused && {
  t utf16_cue_is_refused
  # Bash drops the zero bytes and sees a sheet; chdman sees none, and never ends
  $MK cd u.bin 100 2
  printf 'REM x\nFILE "u.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > utf8
  { printf '\xff\xfe' && tr '\n' '\1' < utf8 | sed 's/./&\x00/g' | tr '\1' '\n'; } > U.cue
  printf '#!%s\nexec timeout 20 "%s" "$@"\n' "$SHIM_BASH" "$PS1" > run && chmod +x run
  ./run > out.txt 2>&1 < /dev/null
  RC=$?
  assert [ "$RC" = 1 ] && assert [ -f u.bin ] && assert has_output "UTF-16" && ok
}

sel subcode_chd_stays && {
  t subcode_chd_stays
  # extractcd leaves the subcode out: a cue has no place for it
  head -c $((2448 * 100)) /dev/urandom > s.bin
  printf 'CD_DA\n\nTRACK AUDIO RW_RAW\nFILE "s.bin" 0 00:01:25\n' > s.toc
  chdman createcd -c none -i s.toc -o S.chd > /dev/null 2>&1
  rm s.bin s.toc
  assert [ "$(chdman info -v -i S.chd | grep -c SUBTYPE:RW_RAW)" = 1 ] || exit
  run_ps1 --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ -s S.bin ] && assert [ -f S.chd ] && assert has_output "is kept" && ok
}

sel wii_wbfs_two_discs && {
  t wii_wbfs_two_discs
  # an RVZ holds one disc, so the others would go with the file
  $MKW gc g.iso 1
  truncate -s 1459978240 g.iso
  $MKW wbfs "T.wbfs" g.iso
  printf '\1' | dd of=T.wbfs bs=1 seek=13 conv=notrunc status=none
  rm g.iso
  for tool in wit internal; do
    WII_WBFS_TOOL=$tool run_wii < /dev/null
    assert [ "$RC" = 1 ] && assert [ -f T.wbfs ] && assert [ ! -e T.rvz ] && assert has_output "holds 2 discs" || exit
  done
  ok
}

# The lock on the games directory does not cover a run on a directory inside it.
sel busy_output_directory && {
  t busy_output_directory
  mkdir sub
  $MK dvd sub/G.iso 100
  echo unfinished > sub/G.chd.part
  exec 8< sub
  flock 8
  run_script -r < /dev/null
  exec 8<&-
  assert [ "$RC" = 1 ] && assert [ -f sub/G.iso ] && assert [ "$(cat sub/G.chd.part)" = unfinished ] && assert has_output "another" || exit
  run_script -r < /dev/null
  assert [ "$RC" = 0 ] && assert [ -f sub/G.chd ] && assert [ ! -e sub/G.iso ] && ok
}

# The sheet is what makes the next run skip the CHD, so it comes last.
sel decompress_places_the_sheet_last && {
  t decompress_places_the_sheet_last
  $MK cd C.bin 100 2
  printf 'FILE "C.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n' > C.cue
  run_script < /dev/null
  mkdir shim
  printf '#!%s\nfor a; do :; done\necho "${a##*/}" >> "%s/moves"\nexec %s "$@"\n' "$SHIM_BASH" "$PWD" "$(command -v mv)" > shim/mv
  chmod +x shim/mv
  PATH="$PWD/shim:$PATH" run_script --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(tr '\n' , < moves)" = "C.bin,C.cue," ] && ok
}

sel zip_of_a_non_ascii_name && {
  t zip_of_a_non_ascii_name
  $MKROM gb "Pokémon.gb"
  before=$(sha1sum < "Pokémon.gb")
  LC_ALL=C run_gb < /dev/null
  assert [ "$RC" = 0 ] && assert [ ! -e "Pokémon.gb" ] || exit
  LC_ALL=C run_gb --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(sha1sum < "Pokémon.gb")" = "$before" ] && assert [ ! -e "Pokémon.zip" ] && ok
}

sel m3u_keeps_what_it_did_not_write && {
  t m3u_keeps_what_it_did_not_write
  $MK dvd "P (Disc 1).iso" 30
  $MK dvd "Q (Disc 1).iso" 30
  mkdir P Q
  printf '# mine\nP (Disc 1).chd\nP (Disc 2).pbp\n' > P/P.m3u
  printf 'Q (Disc 1).cue\r\n' > Q/Q.m3u
  run_script --m3u < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(grep -c . P/P.m3u)" = 3 ] && assert has_output "more in it than the discs" &&
    assert [ "$(cat Q/Q.m3u)" = "Q (Disc 1).chd" ] && ok
}

sel m3u_points_to_the_new_files && {
  t m3u_points_to_the_new_files
  mkdir A C && $MK dvd "A/A (Disc 1).iso" 30 && $MK dvd "A/A (Disc 2).iso" 30 && $MK dvd "B (Disc 1).iso" 30 && $MK dvd "C/C (Disc 1).iso" 30
  # a line whose name without an extension is empty ended the script
  printf '# from https://example.org/\r\nA (Disc 1).iso\r\nA (Disc 2).iso\r\n' > A/A.m3u
  chmod 640 A/A.m3u
  # one that is ours, of a disc since removed
  printf 'C (Disc 1).chd\nC (Disc 2).chd\n' > C/C.m3u
  run_script -r --m3u < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(tr '\r\n' ';,' < A/A.m3u)" = "# from https://example.org/;,A (Disc 1).chd;,A (Disc 2).chd;," ] &&
    assert [ "$(stat -c %a A/A.m3u)" = 640 ] && assert [ "$(cat B/B.m3u)" = "B (Disc 1).chd" ] &&
    assert [ "$(cat C/C.m3u)" = "C (Disc 1).chd" ] && ok
}

sel m3u_keeps_comments_labels_and_links && {
  t m3u_keeps_comments_labels_and_links
  mkdir D E F G
  for i in D E F G; do $MK dvd "$i/$i (Disc 1).iso" 30; done
  printf '# from /old/D (Disc 1).iso\nD (Disc 1).iso\n' > D/D.m3u
  printf 'E (Disc 1).iso|First' > E/E.m3u
  printf '# mine\nF (Disc 1).iso\n' > lists && ln -s ../lists F/F.m3u
  mkdir G/G.m3u
  run_script -r --m3u < /dev/null
  assert [ "$(tr '\n' , < D/D.m3u)" = "# from /old/D (Disc 1).iso,D (Disc 1).chd," ] &&
    assert [ "$(cat E/E.m3u)" = "E (Disc 1).chd|First" ] && assert [ -L F/F.m3u ] &&
    assert [ "$(tr '\n' , < lists)" = "# mine,F (Disc 1).chd," ] && assert has_output "G/G.m3u cannot be read" && {
      printf '# mine\nother.chd' > D/D.m3u && touch -d @1 D/D.m3u && rm -r G E F lists
      run_script -r --m3u < /dev/null
      assert [ "$(stat -c %Y D/D.m3u)" = 1 ] && ok
    }
}

sel decompress_repoints_a_playlist_as_it_was && {
  t decompress_repoints_a_playlist_as_it_was
  $MK dvd "R (Disc 1).iso" 30
  run_script < /dev/null
  printf 'R (Disc 1).chd\r\nother.chd\r\n' > R.m3u
  chmod 644 R.m3u
  run_script --decompress < /dev/null
  assert [ "$RC" = 0 ] && assert [ "$(tr '\r\n' ';,' < R.m3u)" = "R (Disc 1).iso;,other.chd;," ] && assert [ "$(stat -c %a R.m3u)" = 644 ] && ok
}

sel validate_dat_quote_and_comma && {
  t validate_dat_quote_and_comma
  $MKROM gb 'A "B", C.gb'
  cp 'A "B", C.gb' x.gb && mkdir dats && mk_dat dats/t.dat "X" x.gb && rm x.gb
  run_con auto --validate --dat-path dats < /dev/null
  assert [ "$RC" = 0 ] && assert grep -qE '^A "B", C.gb .* true +found$' out.txt && ok
}

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
