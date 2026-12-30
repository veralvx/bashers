#!/usr/bin/env bash
# unzip-files.sh -- extract every archive in the CURRENT directory, each into a
# directory named after the archive, stopping at the first failure.
#
#     unzip-files          # *.7z *.zip *.gz
#     unrar-files          # *.rar
#     untar-files          # *.tar *.tar.gz *.tgz *.tar.bz2 *.tbz2 *.tar.xz *.txz *.tar.zst
#     unzip-files -n       # dry run: list what would be extracted, touch nothing
#
# ONE SCRIPT, THREE NAMES. The three tools differ only in which patterns they
# match and which extractor they run, so they are one file dispatching on $0
# rather than three files drifting apart. nix/packages.nix installs the same
# text under each name.
#
# WHAT "SAFELY" MEANS HERE, since that word does no work on its own:
#
#   1. IT NEVER WRITES INTO AN EXISTING DIRECTORY. If Foo.zip would extract to
#      Foo/ and Foo/ exists, the archive is SKIPPED and reported. Re-running
#      after a partial extraction therefore cannot merge two archives' contents
#      or half-overwrite the first result. This is the difference between a
#      re-runnable command and a destructive one, and it is why there is no
#      overwrite flag: use rm on the directory you meant to replace.
#   2. IT TESTS BEFORE IT WRITES. Every archive is verified (7zz t, unrar t, or
#      a tar listing) and a failure stops the run BEFORE any directory is
#      created for it -- so a corrupt download leaves no half-tree behind.
#   3. IT STOPS AT THE FIRST FAILURE, rather than carrying on and burying the
#      error in scrollback. Exit status is non-zero so a caller sees it too.
#   4. IT REFUSES TO GUESS. No archive matched means exit 1 with a message, not
#      a silent success -- the empty-glob case that makes `for f in *.zip`
#      hand the literal string "*.zip" to the extractor.
#
# EXTRACTION IS FLAT-SAFE BUT NOT PATH-FLAT: x (not e) is used everywhere, so
# the archive's own directory structure survives. e would collapse
# disk1/readme.txt and disk2/readme.txt onto each other.
#
# .gz IS THE ODD ONE. A bare foo.gz holds ONE file and no paths, so 7zz x gives
# a directory containing that file -- which is what the naming rule wants.
# foo.tar.gz is a tar INSIDE a gzip, so it belongs to untar-files, which
# unpacks both layers in one pass; unzip-files skips *.tar.gz explicitly rather
# than leaving a foo.tar behind for someone to unpack by hand.

set -euo pipefail

usage() {
  cat << 'EOF'
usage: unzip-files [-n]        # *.7z *.zip *.gz  (not *.tar.gz -- see untar-files)
       unrar-files [-n]        # *.rar
       untar-files [-n]        # *.tar and its compressed forms

Extracts each archive in the current directory into a directory named after it.
Skips archives whose target directory already exists. Stops at the first error.

  -n, --dry-run   list what would happen, extract nothing
  -h, --help      this text
EOF
}

dry_run=false
case "${1-}" in
  -n | --dry-run) dry_run=true ;;
  -h | --help)
    usage
    exit 0
    ;;
  "") ;;
  *)
    printf 'unknown argument: %s\n\n' "$1" >&2
    usage >&2
    exit 2
    ;;
esac
if (($# > 1)); then
  printf 'unknown argument: %s\n\n' "$2" >&2
  usage >&2
  exit 2
fi

# WHICH TOOL AM I. basename because the store path is the argv[0] a user never
# sees; the name is what nix/packages.nix bound this text to.
self=$(basename "$0")

# GLOBS ARE CASE-INSENSITIVE and empty-safe. nocaseglob catches .ZIP and .Rar
# from Windows-authored sets; nullglob is what makes "no matches" produce an
# empty list rather than the literal pattern. nocasematch does the same for the
# `case` statements below, which nocaseglob does not reach.
shopt -s nullglob nocaseglob nocasematch

declare -a archives=()
case "$self" in
  unrar-files)
    archives=(*.rar)
    ;;
  untar-files)
    archives=(*.tar *.tar.gz *.tgz *.tar.bz2 *.tbz2 *.tar.xz *.txz *.tar.zst)
    ;;
  *)
    # *.tar.gz matches *.gz too, so subtract it: those belong to untar-files.
    for f in *.7z *.zip *.gz; do
      case "$f" in
        *.tar.gz) continue ;;
        *) archives+=("$f") ;;
      esac
    done
    ;;
esac

# GLOBS MATCH DIRECTORIES TOO, and this script CREATES directories named after
# archives — extracting Bundle.tar.7z leaves a "Bundle.tar" directory that the
# untar-files glob would then match and hand to tar. Keep regular files only.
declare -a files=()
for f in "${archives[@]}"; do
  [[ -f $f ]] && files+=("$f")
done
archives=("${files[@]}")

if [[ ${#archives[@]} -eq 0 ]]; then
  printf '%s: no matching archives in %s\n' "$self" "$PWD" >&2
  exit 1
fi

# TARGET NAME: strip ONE extension, except for the two-part tar forms where the
# whole suffix goes. Foo.tar.gz -> Foo, Foo.zip -> Foo, Foo (1993).rar -> Foo (1993).
target_for() {
  case "$1" in
    *.tar.gz | *.tar.bz2 | *.tar.xz | *.tar.zst) printf '%s' "${1%.[tT][aA][rR].*}" ;;
    *.tgz | *.tbz2 | *.txz) printf '%s' "${1%.*}" ;;
    *) printf '%s' "${1%.*}" ;;
  esac
}

# VERIFY, then EXTRACT. Both halves dispatch on the archive rather than on the
# tool name: untar-files should still be right if a .tar turns up beside a
# .tar.zst, and unzip-files must not hand a .rar to the free 7-Zip.
# DISPATCH ON THE OUTERMOST EXTENSION, which is the only one that says which
# tool opens the file. `*.tar.*` would otherwise swallow foo.tar.7z and hand a
# 7z archive to tar, which cannot read it — the tar branch must therefore list
# the compressors tar itself handles, not every name containing ".tar.".
# -spd: 7-Zip takes the archive's own name for a pattern, and reads others too.
verify() {
  case "$1" in
    *.rar) unrar t -idq -- "$1" ;;
    *.7z | *.zip) 7zz t -spd -bso0 -bsp0 -- "$1" > /dev/null ;;
    *.tar | *.tar.gz | *.tgz | *.tar.bz2 | *.tbz2 | *.tar.xz | *.txz | *.tar.zst)
      # --force-local: a colon in the name would mean a remote host.
      tar --force-local -tf "$1" > /dev/null
      ;;
    *) 7zz t -spd -bso0 -bsp0 -- "$1" > /dev/null ;;
  esac
}

extract() {
  local archive=$1 dir=$2
  case "$archive" in
    *.rar) unrar x -y -idq -- "$archive" "$dir/" ;;
    *.7z | *.zip) 7zz x -spd -bso0 -bsp0 -o"$dir" -- "$archive" ;;
    *.tar | *.tar.gz | *.tgz | *.tar.bz2 | *.tbz2 | *.tar.xz | *.txz | *.tar.zst)
      tar --force-local -xf "$archive" -C "$dir"
      ;;
    *) 7zz x -spd -bso0 -bsp0 -o"$dir" -- "$archive" ;;
  esac
}

# Extracted beside its place, and moved there whole: an archive can pass its check
# and still fail to extract. What it holds can be read-only.
partial=
# shellcheck disable=SC2329  # the trap below calls it
cleanup() {
  [[ -n $partial ]] || return 0
  chmod -R u+rwX -- "$partial" 2> /dev/null || true # a FAT stick can refuse it
  rm -rf -- "$partial"
}
trap cleanup EXIT

status=0
for archive in "${archives[@]}"; do
  dir=$(target_for "$archive")

  # A directory named exactly like the archive minus its extension is the one
  # case where extracting would be ambiguous rather than merely awkward.
  if [[ -e $dir ]]; then
    printf '%s: SKIP %s -- %s already exists\n' "$self" "$archive" "$dir" >&2
    status=1
    continue
  fi

  # unrar has no way to take a name as it is.
  if [[ $archive == *.rar && $archive == *[*?]* ]]; then
    printf '%s: SKIP %s -- unrar would take it for a pattern: rename it\n' "$self" "$archive" >&2
    status=1
    continue
  fi

  if $dry_run; then
    printf '%s: would extract %s -> %s/\n' "$self" "$archive" "$dir"
    continue
  fi

  printf '%s: %s -> %s/\n' "$self" "$archive" "$dir"
  # Verification happens BEFORE mkdir so a bad archive leaves nothing behind.
  verify "$archive"
  # Relative: 7-Zip replaces a * in its -o with the archive's name.
  partial=$(mktemp -d "./.$self.XXXXXX")
  mkdir "$partial/new"
  extract "$archive" "$partial/new"
  # The archive can have made it read-only, and then it cannot change parent.
  mode=
  if [[ ! -w $partial/new ]]; then
    mode=$(stat -c %a -- "$partial/new")
    chmod u+w -- "$partial/new"
  fi
  mv -T -- "$partial/new" "$dir"
  [[ -z $mode ]] || chmod "$mode" -- "$dir"
  rmdir -- "$partial"
  partial=
done

exit "$status"
