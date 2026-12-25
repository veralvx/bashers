#!/usr/bin/env bash
# clean-caches, as installed.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Only a signed tag, or a name that was asked for, is evidence.
c=$WORK/caches
mkdir -p "$c"/{tagged/deep,tagged-not,forged,untagged,node_modules} "$c"/$'new\nline'
printf 'Signature: 8a477f597d28d172789f06886806bc55\n' | tee "$c/tagged/CACHEDIR.TAG" "$c"/$'new\nline'/CACHEDIR.TAG "$c/tagged/deep/CACHEDIR.TAG" > /dev/null
echo 'Signature: something else' > "$c/forged/CACHEDIR.TAG"
clean-caches -n --paths node_modules "$c" > "$c.log"
check "clean-caches counts a nested cache once" grep -q '^dry run: 3 cache' "$c.log"
check "clean-caches -n removes nothing" test -d "$c/tagged/deep" -a -d "$c/node_modules" -a -d "$c"/$'new\nline'
check "clean-caches runs" clean-caches -q "$c"
check "clean-caches removes the tagged" test ! -e "$c/tagged" -a ! -e "$c"/$'new\nline'
check "clean-caches keeps the rest" test -d "$c/tagged-not" -a -d "$c/forged" -a -d "$c/untagged" -a -d "$c/node_modules"
# shellcheck disable=SC2016  # $1 is sh's own
check "clean-caches takes a name when asked" sh -c 'clean-caches -q --paths node_modules "$1" && test ! -e "$1/node_modules"' sh "$c"
# shellcheck disable=SC2016  # $1 is sh's own
check "clean-caches refuses a pattern" sh -c '! clean-caches --paths "*" "$1" 2>/dev/null && test -d "$1/untagged"' sh "$c"
check "clean-caches refuses a system root" sh -c '! clean-caches -n /etc 2>/dev/null'

# tagged DIRECTORY...: caches, by their tag
tagged() {
  local d
  for d in "$@"; do
    mkdir -p "$d"
    printf 'Signature: 8a477f597d28d172789f06886806bc55\n' > "$d/CACHEDIR.TAG"
  done
}
d=$WORK/more
mkdir -p "$d/empty" "$d"/names/{build,build-old,rebuild}
check "nothing to remove" exits 0 clean-caches "$d/empty"
check "is said" says "no cache directories found"
check "--paths takes a whole name" exits 0 clean-caches --paths build "$d/names"
check "and no part of one" test ! -e "$d/names/build" -a -d "$d/names/build-old" -a -d "$d/names/rebuild"
check "a path is no name" exits 2 clean-caches --paths names/rebuild "$d"
check "/" exits 2 clean-caches -n /
check "/nix/store" exits 2 clean-caches -n /nix/store
check "or anything in it" exits 2 clean-caches -n "$(dirname -- "$(readlink -f -- "$(command -v clean-caches)")")"
ln -s /etc "$d/etc"
check "a link to a system root" exits 2 clean-caches -n "$d/etc"
tagged "$d/two/x"
check "one bad argument" exits 2 clean-caches "$d/two" "$d/missing"
check "and nothing is touched" test -d "$d/two/x"

tagged "$d"/stuck/{a,b/c}
chmod 500 "$d/stuck/b"
if [ -w "$d/stuck/b" ]; then
  echo "SKIP what cannot be removed or read: this user can do both"
else
  check "one that cannot be removed is a failure" exits 1 clean-caches "$d/stuck"
  check "and the other goes" test ! -e "$d/stuck/a"
  mkdir "$d/unread" && chmod 0 "$d/unread"
  check "a directory it cannot read is one too" exits 1 clean-caches -n "$d/unread"
  chmod 700 "$d/unread"
fi
chmod 700 "$d/stuck/b"

# The script itself, for a stub rm that signals it while it deletes.
script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/clean-caches.sh
tagged "$d"/signal/{a,b,c}
rm=$(command -v rm)
# shellcheck disable=SC2016  # the stub expands them
stub rm <<< 'kill -TERM "$PPID"; exec '"$rm"' "$@"'
PATH="$WORK/stubs:$PATH" check "a signal ends the run" exits 143 "$script" "$d/signal"
check "with the rest untouched" test ! -e "$d/signal/a" -a -d "$d/signal/b" -a -d "$d/signal/c"

# shellcheck disable=SC2016  # the stub expands it
stub find <<< 'kill -TERM "$PPID"'
mkdir "$d/none"
PATH="$WORK/stubs:$PATH" check "also while it searches" exits 143 "$script" "$d/none"
tagged "$d/line/x"
mkdir "$d/line"$'\n'
check "a name that ends in a newline is refused" exits 2 clean-caches "$d/line"$'\n'
ln -s "$d/line"$'\n' "$d/ended"
check "through a link too" exits 2 clean-caches "$d/ended"
check "and the one without it is left alone" test -d "$d/line/x"

mkdir -p "$d"/option/{build,-x}
check "an option is no name" exits 2 clean-caches --paths -n "$d/option"
check "a name that looks like one" exits 0 clean-caches --paths=-x "$d/option"
check "is removed, and nothing else" test ! -e "$d/option/-x" -a -d "$d/option/build"

finish
