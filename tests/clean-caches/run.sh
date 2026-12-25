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

finish
