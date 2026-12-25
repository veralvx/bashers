#!/usr/bin/env bash
# cargo-hash: the script itself, with a stub in place of curl that serves a made-up crates.io.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
CARGO_HASH=${CARGO_HASH:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/cargo-hash.sh}

cd "$WORK"
export WORK NIX_CONFIG="experimental-features = nix-command"
# curl -sf URL, or curl -sSfL URL -o FILE; a missing page is curl's 22
stub curl << 'S'
page=$WORK/web/${2#https://}
[ -f "$page" ] || exit 22
if [ "${3:-}" = -o ]; then cp "$page" "$4"; else cat "$page"; fi
S
PATH=$WORK/stubs:$PATH

# publish NAME VERSION YANKED INDEX-PATH
publish() {
  local crate=web/static.crates.io/crates/$1/$1-$2.crate
  mkdir -p "$(dirname "$crate")" "$(dirname "web/index.crates.io/$4")" "src/$1-$2"
  echo "$1 $2" > "src/$1-$2/lib.rs"
  tar -czf "$crate" -C src "$1-$2"
  printf '{"name":"%s","vers":"%s","cksum":"%s","yanked":%s}\n' \
    "$1" "$2" "$(sha256sum < "$crate" | cut -d' ' -f1)" "$3" >> "web/index.crates.io/$4"
}
publish Tool 1.0.0 false to/ol/tool
publish Tool 1.1.0 false to/ol/tool
publish Tool 2.0.0 true to/ol/tool
publish abc 0.1.0 false 3/a/abc
publish ab 0.1.0 false 2/ab
publish gone 0.1.0 true go/ne/gone
# of the unpacked crate, which fetchCrate hashes
answer() { echo "  src.hash = \"$(nix --extra-experimental-features nix-command hash path --sri --type sha256 "src/$1")\";"; }
stdout() { "$CARGO_HASH" "$@" 2> /dev/null; }

check "the version asked for" test "$(stdout --crate Tool --version 1.0.0)" = "$(answer Tool-1.0.0)"
check "without one, the newest that is not yanked" test "$(stdout -c Tool)" = "$(answer Tool-1.1.0)"
check "a yanked one when asked" test "$(stdout -c Tool -v 2.0.0)" = "$(answer Tool-2.0.0)"
check "the name in any case" test "$(stdout --crate=TOOL)" = "$(answer Tool-1.1.0)"
check "a name of three letters" test "$(stdout -c abc)" = "$(answer abc-0.1.0)"
check "a name of two" test "$(stdout -c ab)" = "$(answer ab-0.1.0)"

echo tampered >> web/static.crates.io/crates/abc/abc-0.1.0.crate
check "a download the index does not describe" exits 1 "$CARGO_HASH" -c abc
check "gives no hash" eval '! says src.hash'
check "a crate that does not exist" exits 1 "$CARGO_HASH" -c nothing
check "a version that does not exist" exits 1 "$CARGO_HASH" -c Tool -v 9
check "lists those that do" says "2.0.0  (yanked)"
check "only yanked versions" exits 1 "$CARGO_HASH" -c gone
check "no crate" exits 2 "$CARGO_HASH"
check "-c=NAME" exits 2 "$CARGO_HASH" -c=Tool

finish
