#!/usr/bin/env bash
# rsync-backup, as installed; the script itself where rsync has to be interrupted.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
SCRIPT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/rsync-backup.sh

# A cache under `app[1]` must not become a pattern for `app1`.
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
mkdir "$r/src/forged" && touch "$r/src/forged/precious"
echo 'Signature: something else' > "$r/src/forged/CACHEDIR.TAG"
rsync-backup --exclude-caches --paths "$r/src" --target "$r/dst" > "$r/log" 2>&1 || cat "$r/log"
check "rsync-backup keeps a directory whose tag is not signed" test -f "$r/dst/src/forged/precious"

# fresh: sources A and B, a backup of both that also holds what is gone from A, and an entry `other`
# that no source has. It is the working directory, and HOME is beside it.
fresh() {
  rm -rf "$WORK/case"
  mkdir -p "$WORK"/case/{A/sub,B,bk/{A,B,other},home/keep}
  cd "$WORK/case"
  echo a > A/a && echo s > A/sub/s && echo b > B/b
  echo gone > bk/A/gone && echo b > bk/B/b && echo o > bk/other/o
  export HOME=$PWD/home
}
# shellcheck disable=SC2329  # `check` calls unchanged, which calls it
tree() { find "${1:-.}" | LC_ALL=C sort; }
# unchanged WANT STATUS ARGUMENTS...: it ends with STATUS, says WANT, and changes nothing here
# shellcheck disable=SC2329  # `check` calls it
unchanged() {
  local want=$1 status=$2 before
  shift 2
  before=$(tree)
  exits "$status" rsync-backup "$@" && says "$want" && [ "$(tree)" = "$before" ]
}

fresh
check "a pair becomes its source" exits 0 rsync-backup -t bk -p A
check "with what is new" cmp A/sub/s bk/A/sub/s
check "and not what is gone" test ! -e bk/A/gone
check "the rest of the target is reported, and stays" says other
check "each of it" test -f bk/B/b -a -f bk/other/o

fresh
check "a dry run changes nothing" unchanged "would prune" 0 -n --prune -t bk -p A
check "--prune removes what matches no source" exits 0 rsync-backup --prune -t bk -p A -p missing
check "and only that" test ! -e bk/other -a ! -e bk/B -a -f bk/A/a
fresh
mkdir bk/missing && echo m > bk/missing/m
check "a source that is missing now" exits 0 rsync-backup --prune -t bk -p A -p missing
check "keeps its backup" test -f bk/missing/m
fresh
check "no source at all" unchanged "not pruning" 0 --prune -t bk -p missing

fresh
rm -r A/*
check "an empty source is refused" unchanged "source is EMPTY" 1 -t bk -p A
check "unless told" exits 0 rsync-backup --allow-empty -t bk -p A
check "which empties its backup" test -d bk/A -a ! -e bk/A/gone

fresh
mkdir -p other/A
check "two sources of one name" unchanged "two sources map" 2 -t bk -p A -p other/A
check "a target in a source" unchanged "inside the source" 2 -t A/sub -p A
check "a source in the target" unchanged "is inside the target" 2 -t bk -p bk/B
check "the target is a source" unchanged "also a source" 2 -t A -p A
check "/ as the target" unchanged "back up into /" 2 -t / -p A
check "/ as a source" unchanged "the whole of /" 2 -t bk -p /
check "a forgotten value" unchanged "looks like another option" 2 -t --prune -p A
home='home directory'
check "the home directory" unchanged "$home" 2 --prune -t home -p A
ln -s home link
HOME=$PWD/link check "however it is reached" unchanged "$home" 2 --prune -t link -p A
HOME=$PWD/home/ check "however it is written" unchanged "$home" 2 --prune -t home -p A
mkdir -p up/me
HOME=$PWD/up/me check "or what holds it" unchanged "$home" 2 --prune -t up -p A
mkdir a:b
HOME=$PWD/a:b check "one with a colon" unchanged "$home" 2 --prune -t a:b -p A

# Without HOME, or as root, the user's is still known.
user_home=$(awk -F: -v uid="$(id -u)" '$3 == uid { print $6 }' /etc/passwd)
if [ -d "$user_home" ]; then
  HOME='' check "one that HOME does not name" unchanged "$home" 2 -n -t "$user_home" -p "$BASH"
fi

fresh
for all in '*' '**' / '/*' '**/*' . './*' '***' '?*' '*?' '/**/*' '//' '- *' '+ x' '!'; do
  check "--exclude=$all is refused" unchanged "exclude" 2 "--exclude=$all" -t bk -p A
done
for some in '*.o' '.*' '*/' '*/*' 'sub/*' '?' 'a*'; do
  check "--exclude $some is not" exits 0 rsync-backup -n --exclude "$some" -t bk -p A
done
exits 0 rsync-backup -t bk -p A
check "an exclusion holds for the target too" exits 0 rsync-backup --exclude /sub -t bk -p A
check "whose copy goes" test ! -e bk/A/sub -a -f bk/A/a

# what a symlink leads to
fresh
mkdir real && echo text > real/notes.txt && ln -s real/notes.txt notes && ln -s A linked
check "a source that is a link to a file" exits 0 rsync-backup -t bk -p notes
check "is backed up as the file" test -f bk/notes.txt -a ! -L bk/notes.txt
check "one to a directory" exits 0 rsync-backup -t bk -p linked
check "as that directory" test -f bk/A/a
echo colon > 'a: b' && mkdir 'c: d' && echo colon > 'c: d/f'
check "a colon names no other machine" exits 0 rsync-backup -t bk -p 'a: b' -p 'c: d'
check "in a file's name or a directory's" test -f 'bk/a: b' -a -f 'bk/c: d/f'
mkdir elsewhere && echo k > elsewhere/k && rm -r bk/A && ln -s ../elsewhere bk/A
check "an entry of the target that is a link is refused" unchanged "is a symlink" 1 -t bk -p A
rm bk/A && mkdir bk/A f && echo x > f/A
ln -s ../elsewhere/k bk/k
check "or to a file" unchanged "is a symlink" 1 -t bk -p elsewhere/k
check "a file is not put into a directory" unchanged "source is a file" 1 -t bk -p f/A

# As on a target that ignores case: two names, one entry.
fresh
cp -p B/b notes && cp -p notes bk/notes && ln bk/notes bk/Notes
check "an entry under two names" exits 0 rsync-backup --prune -t bk -p notes
check "is not pruned" test -f bk/notes -a -f bk/Notes
mkdir -p C && cp -p notes C/Notes
echo newer > C/Notes && echo newer > notes
check "nor is it two backups" unchanged "one entry" 1 -t bk -p notes -p C/Notes
check "of which neither is written" test "$(cat bk/notes)" = b
rm notes
check "though one is missing" unchanged "one entry" 1 -t bk -p notes -p C/Notes
mkdir $'A\n' && echo other > $'A\n/a'
check "a name that ends in a newline is refused" unchanged "newline" 2 -t bk -p $'A\n'
ln -s $'A\n' ended
check "through a link too" unchanged "newline" 2 -t bk -p ended

fresh
exec 8< bk
flock 8
check "one run at a time" unchanged "already running" 2 -t bk -p A
exec 8<&-
mkdir A/locked && chmod 0 A/locked
if [ -r A/locked ]; then
  echo "SKIP an unreadable source: this user reads everything"
else
  check "a source it cannot read whole is a failure" exits 1 rsync-backup -t bk -p A
  check "which deletes nothing" test -f bk/A/gone
fi
chmod 700 A/locked

fresh
stub rsync << 'S'
echo "$@" >> calls
exit 20
S
PATH="$WORK/stubs:$PATH" check "an interrupted run says so" exits 130 "$SCRIPT" --prune -t bk -p A -p missing -p B
check "starts no other pair" test "$(wc -l < calls)" = 1
check "and prunes nothing" test -f bk/other/o

finish
