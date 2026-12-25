#!/usr/bin/env bash
# rsync-backup, as installed.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# rsync-backup: a cache under `app[1]` must not become a pattern for `app1`.
r=$WORK/rsync
mkdir -p "$r"/src/{'app[1]','a*b',plain,'back\slash'}/target "$r"/src/app1/target "$r"/src/aXb/target
for d in 'app[1]' 'a*b' plain 'back\slash'; do
  printf 'Signature: 8a477f597d28d172789f06886806bc55\n' > "$r/src/$d/target/CACHEDIR.TAG"
  touch "$r/src/$d/target/junk"
done
touch "$r"/src/{app1,aXb}/target/precious
for _ in 1 2; do
  rsync-backup --exclude-caches --paths "$r/src" --target "$r/dst" > "$r/log" 2>&1 || cat "$r/log"
done
check "rsync-backup keeps app1" test -n "$(find "$r/dst" -path '*app1/target/precious')"
check "rsync-backup keeps aXb" test -n "$(find "$r/dst" -path '*aXb/target/precious')"
check "rsync-backup excludes every tagged cache" test -d "$r/dst/src/plain" -a -z "$(find "$r/dst" -name junk)"

finish
