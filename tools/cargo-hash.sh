#!/usr/bin/env bash
# cargo-hash — print the `src.hash` for a crates.io crate, without building.
#
# The other half of a buildRustPackage, `cargoHash`, CANNOT be obtained this way:
# it covers the vendored dependency tree, which only exists once cargo has
# resolved the lock file. That one comes out of a failed build. This script says
# so at the end rather than pretending otherwise.
#
# Procedure and failure modes: docs/cargo-hash.md

# writeShellApplication injects errexit, nounset and pipefail into the wrapper,
# so the INSTALLED tool is strict either way. This line is for the file as it
# sits here: `bash tools/cargo-hash.sh` during development should behave like
# the thing that ships, and without it the two differ exactly where it matters
# -- an unset variable or a failing pipe stage passes silently in one and aborts
# in the other. Every other body in tools/ does the same; this was the only one
# that did not.
set -euo pipefail

usage() {
  cat << 'EOF'
cargo-hash — the src.hash for a crates.io crate, read from the sparse index

USAGE
    cargo-hash --crate NAME [--version VER]
    cargo-hash -c NAME [-v VER]

    Both forms are accepted:  --crate imi   and   --crate=imi

OPTIONS
    -c, --crate NAME     crate name (required)
    -v, --version VER    version to pin. Default: the newest non-yanked one
    -h, --help           this text

OUTPUT
    stdout   one line: the `src.hash = "...";` to paste.
    stderr   the crate, version, checksum and the list of published versions,
             so a pin is a choice rather than a guess.

    That split means `cargo-hash -c imi | grep -o 'sha256-.*'` works, and so
    does reading it interactively.

WHAT THIS CANNOT DO
    `cargoHash` is not in the index. Set it to lib.fakeHash, run
    `nix build .#<pkg>`, and paste the value the failure prints. See
    https://github.com/veralvx/bashers/blob/main/docs/cargo-hash.md
EOF
}

crate=""
version=""

# Accept `--flag value` and `--flag=value`. The =-form is split before the case,
# so each flag is written once rather than twice.
while [ "$#" -gt 0 ]; do
  arg=$1
  val=""
  has_val=0
  case $arg in
    --*=*)
      val=${arg#*=}
      arg=${arg%%=*}
      has_val=1
      ;;
  esac

  case $arg in
    -h | --help)
      usage
      exit 0
      ;;
    -c | --crate)
      if [ "$has_val" -eq 1 ]; then
        crate=$val
      else
        shift
        [ "$#" -gt 0 ] || {
          echo "cargo-hash: --crate needs a value" >&2
          exit 2
        }
        crate=$1
      fi
      ;;
    -v | --version)
      if [ "$has_val" -eq 1 ]; then
        version=$val
      else
        shift
        [ "$#" -gt 0 ] || {
          echo "cargo-hash: --version needs a value" >&2
          exit 2
        }
        version=$1
      fi
      ;;
    -c=* | -v=*)
      # Rejecting this is correct -- getopt convention is `-c value`, not
      # `-c=value`, and accepting it would silently treat "=imi" as the name.
      # But "unknown argument" does not point at the fix, so say the fix.
      echo "cargo-hash: short flags take a space, not '=': use '${arg%%=*} ${arg#*=}'" >&2
      exit 2
      ;;
    *)
      echo "cargo-hash: unknown argument: $arg" >&2
      echo "try: cargo-hash --help" >&2
      exit 2
      ;;
  esac
  shift
done

if [ -z "$crate" ]; then
  echo "cargo-hash: --crate is required" >&2
  usage >&2
  exit 2
fi

# The sparse-index path depends on the NAME LENGTH, and a wrong form returns a
# bare 404 rather than anything explanatory. Three-character names are the trip:
# `im/i/imi` looks right and is not.
# LOWERCASED FIRST. crates.io index paths are lowercase, and a capitalised name
# returns a bare 404 rather than a redirect: index.crates.io/se/rd/Serde is 404
# where se/rd/serde is 200. Crate names are case-insensitive for registration,
# so `cargo-hash -c Serde` is a reasonable thing to type and used to fail with
# "no index entry", which points at the wrong problem.
key=${crate,,}

n=${#key}
case $n in
  1 | 2) path="$n/$key" ;;
  3) path="3/${key:0:1}/$key" ;;
  *) path="${key:0:2}/${key:2:2}/$key" ;;
esac

url="https://index.crates.io/$path"
body=$(curl -sf "$url") || {
  echo "cargo-hash: no index entry at $url" >&2
  echo "  the crate may not exist, or the name may be misspelled." >&2
  exit 1
}

# One JSON object per line, oldest first.
if [ -z "$version" ]; then
  version=$(printf '%s\n' "$body" | jq -r 'select(.yanked == false) | .vers' | tail -n1)
  [ -n "$version" ] || {
    echo "cargo-hash: $crate has no non-yanked versions" >&2
    exit 1
  }
  echo "cargo-hash: no --version given; using newest non-yanked: $version" >&2
fi

line=$(printf '%s\n' "$body" | jq -c --arg v "$version" 'select(.vers == $v)')
[ -n "$line" ] || {
  echo "cargo-hash: $crate has no version $version" >&2
  echo "  published versions:" >&2
  printf '%s\n' "$body" | jq -r '"    \(.vers)\(if .yanked then "  (yanked)" else "" end)"' >&2
  exit 1
}

yanked=$(printf '%s' "$line" | jq -r '.yanked')
cksum=$(printf '%s' "$line" | jq -r '.cksum')
# The name as registered: the download host is case-sensitive.
crate=$(printf '%s' "$line" | jq -r '.name')

# THE INDEX CKSUM IS NOT THE ANSWER, and printing it as one was this script's
# original bug. crates.io's `cksum` is the SHA-256 of the .crate FILE;
# fetchCrate defaults to unpack = true, which routes through fetchzip, whose
# hash is the NAR hash of the UNPACKED directory. The two never match, so a
# hash taken from the index is rejected by every build that uses it. Verified
# against a pin of imi 0.1.7 that builds, which
# equals the NAR hash, not the cksum.
#
# So the cksum is still fetched -- as an INTEGRITY CHECK on the download,
# which is worth having -- and the value that gets printed is computed from
# the unpacked crate.
cksum_sri="sha256-$(
  printf '%s' "$cksum" |
    sed 's/../\\x&/g' |
    xargs -0 printf |
    base64 -w0
)"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

crate_url="https://static.crates.io/crates/${crate}/${crate}-${version}.crate"
if ! curl -sSfL "$crate_url" -o "$work/c.crate"; then
  echo "cargo-hash: could not download $crate_url" >&2
  exit 1
fi

# Integrity: the bytes we hash must be the bytes the index describes.
got_cksum=$(sha256sum "$work/c.crate" | cut -d' ' -f1)
if [ "$got_cksum" != "$cksum" ]; then
  echo "cargo-hash: downloaded .crate does not match the index cksum" >&2
  echo "  index:      $cksum" >&2
  echo "  downloaded: $got_cksum" >&2
  exit 1
fi

mkdir "$work/x"
tar xzf "$work/c.crate" -C "$work/x"
# fetchzip strips the single root directory, so the NAR hash is of the crate's
# CONTENTS -- hash the directory tar just created, not its parent.
inner=$(find "$work/x" -mindepth 1 -maxdepth 1 -type d)
sri=$(nix --extra-experimental-features nix-command hash path --sri --type sha256 "$inner")

yanked_note=""
[ "$yanked" = true ] && yanked_note="   <- YANKED"

# Only the answer goes to stdout; context, the version list and the cargoHash
# reminder go to stderr. So `cargo-hash -c imi | grep -o 'sha256-.*'` and
# `cargo-hash -c imi >> file` both get exactly one useful line.
{
  echo
  echo "  crate    $crate"
  echo "  version  $version$yanked_note"
  echo "  cksum    $cksum"
  echo "           (= $cksum_sri as SRI — the FILE hash, which is NOT what"
  echo "            fetchCrate wants; shown only so the difference is visible)"
  echo
  echo "  published versions:"
  printf '%s\n' "$body" | jq -r '"    \(.vers)\(if .yanked then "  (yanked)" else "" end)"'
  echo
  echo "  (cargoHash is a separate value and needs a build --"
  echo "   see cargo-hash --help)"
  echo
} >&2

echo "  src.hash = \"$sri\";"
