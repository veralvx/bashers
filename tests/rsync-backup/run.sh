#!/usr/bin/env bash
# rsync-backup, as installed; the script itself where a program is a stub.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/rsync-backup.sh
signature="Signature: 8a477f597d28d172789f06886806bc55"

# fresh: sources A and B, a backup of both that also holds what is gone from A, and an entry `other` that
# no source has. It is the working directory, and HOME is in it.
fresh() {
  chmod -R u+rwx "$WORK/case" 2> /dev/null || true
  rm -rf "$WORK/case"
  mkdir -p "$WORK"/case/{A/sub,B,bk/{A,B,other},home/keep}
  cd "$WORK/case"
  echo a > A/a && echo s > A/sub/s && echo b > B/b
  echo gone > bk/A/gone && echo b > bk/B/b && echo o > bk/other/o
  export HOME=$PWD/home
}
# shellcheck disable=SC2329  # unchanged calls it
tree() { find . | LC_ALL=C sort; }
# unchanged WANT STATUS ARGUMENTS...: it ends with STATUS, says WANT, and changes nothing here
# shellcheck disable=SC2329  # `check` calls it
unchanged() {
  local want=$1 status=$2 before
  shift 2
  before=$(tree)
  exits "$status" rsync-backup "$@" && says "$want" && [ "$(tree)" = "$before" ]
}
# stubbed WHAT STATUS ARGUMENTS...: the script, with the stubs
stubbed() {
  local what=$1 status=$2
  shift 2
  PATH="$WORK/stubs:$PATH" check "$what" exits "$status" "$script" "$@"
  rm -r "$WORK/stubs"
}

# ---------- the backup ----------

fresh
check "a backup becomes its source" exits 0 rsync-backup -t bk A
check "with what is new" cmp A/sub/s bk/A/sub/s
check "and not what is gone" test ! -e bk/A/gone
check "which is said" says "deleting gone"
check "the rest of the target stays" test -f bk/B/b -a -f bk/other/o
check "and is listed" says "not of a PATH, kept  $PWD/bk/other"
check "the summary" says "1 backed up, 0 skipped, 0 failed"

fresh
check "a dry run changes nothing" unchanged "would remove  $PWD/bk/other" 0 -n --prune -t bk A
check "and says what would be deleted" says "deleting   gone"
check "--prune removes what is not of a source" exits 0 rsync-backup --prune -t bk A
check "all of it" test "$(ls bk)" = A
fresh
exits 0 rsync-backup -t bk A
check "a dry run with an exclusion" unchanged "deleting   a" 0 -n --exclude a -t bk A
stub rsync <<< 'exit 23'
stubbed "one that fails" 1 -n -t bk A
fresh
mkdir bk/lost+found
touch bk/.hidden
ln -s A bk/link
touch bk/odd $'bk/odd\n'
check "whatever its name ends in" exits 0 rsync-backup --prune -t bk A
check "but for what is the file system's" test "$(ls -A bk)" = $'A\nlost+found'
fresh
mkdir $'\351\\d' # no UTF-8, and a backslash: see base_name
for _ in 1 2; do LC_ALL=C.UTF-8 exits 0 rsync-backup -t bk $'\351\\d/'; done
check "a name that Bash cannot cut" test -d $'bk/\351\\d' -a "$(find bk -mindepth 1 -maxdepth 1 -printf x)" = xxxx

fresh
ln A/a A/hard && ln -s a A/soft && chmod 640 A/a && touch -d 2001-01-01 A/a A
truncate -s 4M A/sparse
check "links, modes, times" exits 0 rsync-backup -t bk A
check "a hard link" test bk/A/a -ef bk/A/hard
check "a symbolic one" test "$(readlink bk/A/soft)" = a
check "the mode and the time" test "$(stat -c '%a %Y' bk/A/a)" = "$(stat -c '%a %Y' A/a)"
check "those of the directory" test "$(stat -c '%a %Y' bk/A)" = "$(stat -c '%a %Y' A)"
chmod 600 A/a
check "a mode that is changed" exits 0 rsync-backup -t bk A
check "is, too" test "$(stat -c %a bk/A/a)" = 600
check "holes" test "$(stat -c %b bk/A/sparse)" -lt 1000

# Changes that keep the size and the second
fresh
echo old1 > A/k1 && echo old2 > A/k2 && touch -d '2001-01-01 00:00:00.123456789' A/k1
touch -d '2001-01-01 00:00:00.223456789' A/k2
check "a file" exits 0 rsync-backup -t bk A
mv A/k2 A/k1
check "another of its size and second in its place" exits 0 rsync-backup -t bk A
check "is copied" cmp A/k1 bk/A/k1
check "and its old name goes" test ! -e bk/A/k2
ctime=$(stat -c %z bk/A/k1)
check "once more" exits 0 rsync-backup -t bk A
check "copies nothing" test "$(stat -c %z bk/A/k1)" = "$ctime"

rm -r A/sub bk/A/sub && touch -d '2001-01-01 00:00:00' bk/A/k1 bk/A/a && touch -d '2001-01-01 00:00:00.5' A/a
check "where the target has whole seconds" exits 0 rsync-backup -n -t bk A
check "neither" test "$(grep -c '^>f' "$WORK/.log")" = 0

# Directories that cannot be written, as in Go's module cache
fresh
mkdir -p A/p/a A/p/b bk/other/z/z && touch A/p/{a,b}/{f,g}
touch bk/other/z/z/f && chmod 555 A/p/a A/p/b A/p && chmod 0 bk/other/z/z bk/other/z
check "read-only directories in each other" exits 0 rsync-backup --prune -t bk A
chmod u+w A/p/b && rm A/p/b/f && chmod 555 A/p/b
check "in which something went" exits 0 rsync-backup -t bk A
check "are the same" test ! -e bk/A/p/b/f -a "$(stat -c %a bk/A/p bk/A/p/b)" = $'555\n555' -a ! -e bk/other
fresh
mkdir -p A/ro/x A/ro2/y bk/other/ro && echo 1 > A/ro/x/g && echo 1 > A/ro2/y/g && echo 1 > bk/other/ro/g
chmod 555 A/ro/x A/ro2/y A/ro2 bk/other/ro
check "read-only directories" exits 0 rsync-backup -t bk A
chmod u+w A/ro2 A/ro2/y && chmod u+w A/ro/x && mv A/ro/x A/moved && chmod 555 A/moved && rm -r A/ro2 && ln -s ../moved A/ro/x
check "one that became a link, and one that went" exits 0 rsync-backup --prune -t bk A
check "are replaced" test -L bk/A/ro/x -a -f bk/A/moved/g -a ! -e bk/A/ro2 -a ! -e bk/other
check "and the modes are those of the source" test "$(stat -c %a bk/A/moved)" = 555
echo 1 > A/f && chmod 555 A
check "a PATH that is one" exits 0 rsync-backup -t bk A
chmod 755 A && rm A/f && chmod 555 A
check "in which something went" exits 0 rsync-backup -t bk A
check "is the same" test ! -e bk/A/f -a "$(stat -c %a bk/A)" = 555 -a -z "$(find bk -name '.rsync-backup*')"

# Names of one file, which are no twins: see no_twins
fresh
echo x > 'A/a ' && ln 'A/a ' A/c && ln 'A/a ' 'A/ d'
check "hard links with a blank at an end" exits 0 rsync-backup -t bk A
check "are links" test 'bk/A/a ' -ef 'bk/A/ d' -a 'bk/A/a ' -ef bk/A/c
cp -p A/c A/copy && mv A/copy A/c
check "one that is none any more" exits 0 rsync-backup -t bk A
check "has its content" cmp A/c bk/A/c
check "and what is gone goes, too" test ! -e bk/A/gone

fresh
mkdir bk/A/x bk/A/y && echo p > bk/A/x/p && echo x > A/x && mkdir A/sub2 && echo f > bk/A/sub2
check "a file for a directory, and the reverse" exits 0 rsync-backup -t bk A
check "become the source" diff -r A bk/A

# What could not be copied may be there only under its old name.
fresh
mkdir A/new bk/A/old && echo only > A/new/f && cp -p A/new/f bk/A/old/f
echo fine > A/fine
chmod 0 A/new/f
if [ -r A/new/f ]; then
  echo "SKIP a source that cannot be read: this user reads everything"
else
  check "a copy that fails" exits 1 rsync-backup --prune -t bk A
  check "deletes nothing" test -f bk/A/old/f -a -f bk/A/gone -a -f bk/other/o
  check "and the rest is copied" test -f bk/A/fine
  check "is said" says "'A': not all was copied, and nothing deleted"
  check "so nothing is pruned" says "nothing is pruned"
  mkdir C && chmod 0 C && mkdir bk/C && echo c > bk/C/c
  check "a source that cannot be listed is not an empty one" exits 1 rsync-backup --allow-empty -t bk C
  check "its backup stays" test -f bk/C/c
  chmod 700 C && mkdir bk/shut && chmod 300 bk/shut
  check "nor a target" exits 1 rsync-backup -t bk/shut A
  check "which is named" says "cannot read the target"
  mkdir bk/shut/C && echo c > bk/shut/C/c && chmod 300 bk/shut/C && chmod 700 bk/shut
  check "nor a backup" exits 1 rsync-backup -t bk/shut C
  check "that is none the less there" says "it is empty, and its backup is not"
  chmod -R u+rwx bk
fi

# To replace a directory is to delete it, too
fresh
mkdir A/new bk/A/old 'bk/A/old[1]' && echo 1 > A/new/1 && echo 2 > A/new/2 && cp -p A/new/* bk/A/old && ln -s new A/old
echo f > 'A/old[1]' && echo only > 'bk/A/old[1]/f'
stub rsync <<< "case \$* in *--delete*) exec $(command -v rsync) \"\$@\" ;; esac; $(command -v rsync) --exclude=/new/2 \"\$@\"; exit 23"
stubbed "a copy that fails, and a link for a directory" 1 -t bk A
check "the directory stays" test "$(ls bk/A/old)" = $'1\n2' -a -f 'bk/A/old[1]/f'
check "then, without the failure" exits 0 rsync-backup -t bk A
check "both are replaced" test -L bk/A/old -a -f 'bk/A/old[1]' -a -f bk/A/new/2

# The second run copies, too: what replaces a directory
fresh
mkdir bk/A/p && echo x > bk/A/p/x && echo only > bk/A/old && cp -p bk/A/old A/p
stub rsync <<< "case \$* in *--delete*) $(command -v rsync) --filter='hide /p' \"\$@\"; exit 23 ;; esac; exec $(command -v rsync) \"\$@\""
stubbed "a copy of that which fails" 1 -t bk A
check "is said, with where it is" says "not all was copied, and what was deleted is in $PWD/bk/A/.rsync-backup."
check "loses nothing" test "$(cat bk/A/.rsync-backup.*/old bk/A/.rsync-backup.*/p/x)" = $'only\nx'
touch -d 2001-01-01 A
check "the next run" exits 0 rsync-backup -t bk A
check "leaves no trace" diff -r A bk/A
check "nor in the time" test "$(stat -c %Y bk/A)" = "$(stat -c %Y A)"

fresh
echo "rsync alias --from0 --exclude=a --from0" > home/.popt
check "the options of ~/.popt" env RSYNC_ICONV=utf-8,latin1 RSYNC_MAX_ALLOC=1 rsync-backup -t bk A
check "and of RSYNC_* are not used" test -f bk/A/a
stub getent <<< "$(command -v sleep) 2; exec $(command -v getent) \"\$@\""
TMOUT=1 stubbed "nor is \$TMOUT" 0 -t bk A

# ---------- options ----------

fresh
for some in "-t" "--target" "--target=" "-t=" "--exclude" "--exclude="; do
  check "$some without a value" unchanged "requires a value" 2 A "$some"
done
check "a forgotten value" unchanged "looks like another option" 2 -t --prune A
check "no target" unchanged "no --target" 2 A
check "an unknown option" unchanged "unknown option: --frob" 2 -t bk --frob A
check "a switch with a value" unchanged "unknown option: --prune=yes" 2 -t bk --prune=yes A
check "an empty path" unchanged "a PATH is empty" 2 -t bk ""
check "--help" exits 0 rsync-backup --help
check "-h" exits 0 rsync-backup -t bk -h
mkdir -- -A && echo d > -A/d
check "a path after --" exits 0 rsync-backup -t=bk -- -A
check "that looks like an option" test -f bk/-A/d
mkdir ./-t && check "a target that does" exits 0 rsync-backup --target=-t A
check "has the backup" test -f ./-t/A/a
check "--verbose" exits 0 rsync-backup -v -t ./-t B
check "lists what is copied" grep -qx b "$WORK/.log"

fresh
mkdir home/Documents && echo d > home/Documents/d
check "no path: the defaults that exist" exits 0 rsync-backup -t bk
check "are backed up" test -f bk/Documents/d
check "and the others skipped" says "1 backed up, 5 skipped, 0 failed"
check "--defaults" exits 0 rsync-backup -d -t bk A home/Documents
check "adds them, each once" says "2 backed up, 5 skipped, 0 failed"
mkdir 0
check "variables of the script's names" exits 0 env SOURCES=x GIVEN=x OPTIONAL=x ON=x MOUNTED=x rsync-backup -t bk 0
check "no home" env -u HOME rsync-backup -t bk A
HOME='' check "then no defaults" unchanged "HOME is not set" 2 -t bk
rm -r home/Documents
check "none of them" unchanged "0 backed up, 6 skipped" 1 --prune -t bk
check "prunes nothing" says "nothing is pruned"

# ---------- names ----------

fresh
mkdir -p real/music other/A && echo m > real/music/m && ln -s real/music Music && ln -s real/music/m song
check "what a link leads to" exits 0 rsync-backup -t bk Music/ song
check "is backed up under the name that was given" test -f bk/Music/m -a -f bk/song -a ! -L bk/song
rm Music
check "a link that is gone" exits 1 rsync-backup --prune -t bk Music A
check "keeps its backup" test -f bk/Music/m -a -f bk/other/o
check "the working directory" exits 0 env -C A rsync-backup -t ../bk .
check "has its own name" test -f bk/A/sub/s
check "so has the one above" exits 0 env -C A/sub rsync-backup -n -t ../../bk ..
check "in the target" says "->  $PWD/bk/A"
check "a path twice" exits 0 rsync-backup -t bk A ./A "$PWD/A/"
check "is one" says "1 backed up"
check "two of one name" unchanged "two paths have the name A" 2 -t bk A other/A
# shellcheck disable=SC2016  # a name
odd=($'end\n' 'a: b' ' ' '*' '@' '[x]' 'a"b' "a'b" '$(x)' 'back\slash' $'\xff' '-')
for name in "${odd[@]}"; do mkdir "./$name" && echo o > "./$name/o" && echo f > "./f$name"; done
check "odd names" exits 0 rsync-backup -t bk -- "${odd[@]/#/./}" "${odd[@]/#/f}"
for name in "${odd[@]}"; do
  check "such as $(printf %q "$name")" test -f "bk/$name/o" -a -f "bk/f$name"
done
check "then with --prune" exits 0 rsync-backup --prune -t bk -- "${odd[@]/#/./}" "${odd[@]/#/f}"
check "they stay" test "$(find bk -mindepth 1 -maxdepth 1 -printf x)" = "$(printf 'x%.0s' "${odd[@]}" "${odd[@]}")"
check "a colon" exits 0 rsync-backup -t bk 'a: b'
check "names no other machine" test -f 'bk/a: b/o'

# ---------- what is refused ----------

fresh
check "a path that is missing" exits 1 rsync-backup --prune -t bk A missing
check "is said" says "'missing': no such file or directory"
check "and keeps the rest" test ! -e bk/A/gone -a -f bk/other/o
fresh
check "a target that is missing" unchanged "no such directory: 'stick/backup'" 1 -t stick/backup A
check "or is a file" unchanged "not a directory" 2 -t A/a B
rm -r A/*
rm bk/A/gone && echo h > bk/A/.hidden
check "an empty source" unchanged "it is empty, and its backup is not" 1 -t bk A
check "unless told" exits 0 rsync-backup --allow-empty -t bk A
check "which empties its backup" test -d bk/A -a ! -e bk/A/.hidden

fresh
check "a target in a source" unchanged "the target is in 'A'" 2 -t A/sub A
check "a source in the target" unchanged "'bk/B' is in the target" 2 -t bk bk/B
check "the target as a source" unchanged "'A' is in the target" 2 -t A A
check "/ as a source" unchanged "the whole of /" 2 -t bk /
# -n, in case they are not refused
for dir in / /etc /usr/local /var /var/lib /proc/1; do
  check "$dir as the target" unchanged "it is the system's" 2 -n -t "$dir" A
done
home='home directory'
check "the home directory" unchanged "$home" 2 --prune -t home A
ln -s home link
HOME=$PWD/link check "however it is reached" unchanged "$home" 2 -t link A
HOME=$PWD/home/ check "however it is written" unchanged "$home" 2 -t home A
mkdir -p up/me
HOME=$PWD/up/me check "or what holds it" unchanged "$home" 2 -t up A
mkdir bk/me
HOME=$PWD/bk/A check "the directory of a backup" unchanged "$home" 2 -t bk A
mkdir a:b
HOME=$PWD/a:b check "one with a colon" unchanged "$home" 2 -t a:b A
user_home=$(awk -F: -v uid="$(id -u)" '$3 == uid { print $6 }' /etc/passwd)
if [ -r "$user_home" ]; then
  HOME='' check "one that HOME does not name" unchanged "$home" 2 -n -t "$user_home" "$BASH"
fi
stub getent <<< "case \$* in 'passwd me') echo me:x:1000:1000::$PWD/up/me:/bin/sh ;; 'passwd no') exit 2 ;; esac"
PATH="$WORK/stubs:$PATH" SUDO_USER=me check "that of who ran sudo" exits 2 "$script" -t up A
check "is one" says "$home"
SUDO_USER='no' stubbed "a user that is not known" 0 -t up A
stub getent <<< 'exit 1'
stubbed "users that cannot be listed" 1 -t bk A
check "are not none" says "cannot list the home directories"

fresh
mkdir elsewhere && echo k > elsewhere/k && rm -r bk/A && ln -s ../elsewhere bk/A
check "a backup that is a link" unchanged "is a link" 1 -t bk A
rm bk/A && ln -s ../elsewhere/k bk/a
check "or one to a file" unchanged "is a link" 1 -t bk A/a
rm bk/a && mkdir bk/a && echo f > bk/A
check "a file onto a directory" unchanged "bk/a is a directory" 1 -t bk A/a
check "and the reverse" unchanged "bk/A is not a directory" 1 -t bk A

# As on a target that ignores case: two names, one entry.
fresh
cp -p B/b notes && cp -p notes bk/notes && ln bk/notes bk/Notes
check "an entry under two names" exits 0 rsync-backup --prune -t bk notes
check "is not pruned" test -f bk/notes -a -f bk/Notes
mkdir C && echo newer > C/Notes && echo newer > notes
check "nor is it two backups" unchanged "is Notes" 1 -t bk notes C/Notes
echo 1 > A/twin && echo 2 > A/Twin && echo 3 > A/hard && ln A/hard A/Hard
echo 1 > A/é && echo 2 > A/É
check "two names in a PATH" exits 0 rsync-backup -t bk A
check "are two" test "$(cat bk/A/twin bk/A/Twin)" = $'1\n2'
echo gone > bk/A/gone
stub rsync <<< "case \$* in */none/*) echo ./; exit 11 ;; esac; exec $(command -v rsync) \"\$@\""
stubbed "or cannot be known" 1 -t bk A
check "which is said, too" says "cannot be listed, and nothing is deleted"
check "and deletes nothing" test -f bk/A/gone
linked() {
  stub rsync <<< "$(command -v rsync) \"\$@\" || exit; [ ! -d '$PWD/bk/A' ] || ln -f '$PWD/bk/A/twin' '$PWD/bk/A/Twin'"
}
linked
stubbed "unless they are links in the target" 0 -t bk A

# one_entry NAME OTHER: they are one in bk/A, which lists the first
one_entry() {
  stub rsync << EOF
$(command -v rsync) "\$@" || exit
[ ! -d $(printf %q "$PWD/bk/A") ] || ln -f $(printf '%q %q' "$PWD/bk/A/$1" "$PWD/bk/A/$2")
EOF
  stub find << EOF
case \$* in *-type*) exec $(command -v find) "\$@" ;; esac
$(command -v find) "\$@" | while IFS= read -rd '' name; do
  [[ \$name == $(printf %q "$2") ]] || printf '%s\0' "\$name"
done
EOF
}
# Without a UTF-8 locale, rsync escapes É. It escapes a newline in any
for twin in É 'A x' $'A\nx'; do
  for locale in C C.UTF-8; do
    fresh
    one=${twin/É/é} && one=${one/A/a}
    echo kept > "A/$one" && echo lost > "A/$twin"
    one_entry "$one" "$twin"
    LC_ALL=$locale stubbed "$(printf 'a twin: %q, in %s' "$twin" "$locale")" 1 -t bk A
    check "which is said" says "and one of them is lost. Nothing"
    check "and nothing goes" test -f bk/A/gone
  done
done
fresh
echo 1 > A/twin && echo 2 > A/Twin && ln A/twin A/a-link && ln A/twin A/z-link
one_entry Twin twin
stubbed "one that has other links" 1 -t bk A
fresh
echo 1 > A/Name && ln -s Name A/name
one_entry name Name
stubbed "a link to the other one" 1 -t bk A
fresh
echo 1 > A/link && ln A/link A/Link
one_entry link Link
stubbed "but not two links of one file" 0 -t bk A

fresh
cp -p B/b notes && cp -p notes bk/notes && ln bk/notes bk/Notes
mkdir C && echo newer > C/Notes
rm notes
check "though one is missing" unchanged "is notes" 1 -t bk notes C/Notes

fresh
exec 8< bk
flock 8
check "one run at a time" unchanged "another rsync-backup is writing" 1 -t bk A
exec 8<&-
stub flock <<< 'exit 66'
stubbed "a target that cannot be locked" 0 -t bk A
check "is said" says "cannot be locked"

# ---------- exclusions ----------

fresh
for all in '*' '**' / '/*' '**/*' . './*' '***' '?*' '*?' '/**/*' '//'; do
  check "--exclude=$all is refused" unchanged "matches everything" 2 "--exclude=$all" -t bk A
done
for rule in '- *' '+ x' '!'; do
  check "--exclude=$rule is refused" unchanged "is a rule" 2 "--exclude=$rule" -t bk A
done
for some in '*.o' '.*' '*/' '*/*' 'sub/*' '?' 'a*'; do
  check "--exclude $some is not" exits 0 rsync-backup -n --exclude "$some" -t bk A
done
exits 0 rsync-backup -t bk A
check "what is excluded" exits 0 rsync-backup --exclude /sub --exclude zz -t bk A
check "goes from the backup too" test ! -e bk/A/sub -a -f bk/A/a
check "a file that is a source" exits 0 rsync-backup --exclude a -t bk A/a
check "is not excluded" test -f bk/a

fresh
mkdir -p src/{'app[1]','a*b','q?',plain,'back\slash','b\[',app1,aXb,'b\\[','q1'}/target/in
for dir in 'app[1]' 'a*b' 'q?' plain 'back\slash' 'b\['; do
  printf '%s\n# a test\n' "$signature" > "src/$dir/target/CACHEDIR.TAG"
done
for dir in src/*/target/in; do touch "$dir/file"; done
check "caches, before" exits 0 rsync-backup -t bk src
check "--exclude-caches" exits 0 rsync-backup --exclude-caches -t bk src
(cd src && printf '%s\n' {app1,aXb,'b\\[',q1}/target/in/file) | LC_ALL=C sort > want
(cd bk/src && find . -name file | sed 's|^\./||' | LC_ALL=C sort) > got
check "leaves out each that is tagged, and no other" diff want got
mkdir src/{forged,short,dir} src/dir/CACHEDIR.TAG
echo 'Signature: something else' > src/forged/CACHEDIR.TAG && printf %.42s "$signature" > src/short/CACHEDIR.TAG
touch src/{forged,short,dir}/file
check "a tag that is none" exits 0 rsync-backup --exclude-caches -t bk src
check "leaves out nothing" test -f bk/src/forged/file -a -f bk/src/short/file -a -f bk/src/dir/file
echo "$signature" > src/CACHEDIR.TAG
check "a source that is tagged itself" exits 0 rsync-backup --exclude-caches -t bk src
check "is backed up" test -f bk/src/app1/target/in/file -a ! -e bk/src/plain/target
check "which is said" says "tagged as a cache itself"
mkdir -p 's[r]c*/target' && echo "$signature" > 's[r]c*/target/CACHEDIR.TAG'
check "a cache in a PATH that looks like a pattern" exits 0 rsync-backup --exclude-caches -t bk 's[r]c*'
check "is left out" test -d 'bk/s[r]c*' -a ! -e 'bk/s[r]c*/target'
mkdir -p $'half/a\\\xc3\\b' && echo "$signature" > $'half/a\\\xc3\\b/CACHEDIR.TAG' # see base_name
LC_ALL=C.UTF-8 check "one that Bash cannot cut" exits 0 rsync-backup --exclude-caches -t bk half
check "is, too" test -d bk/half -a -z "$(ls bk/half)"

# ---------- disks ----------

fresh
mkdir -p A/disk bk/A/disk && echo p > bk/A/disk/p
printf '%s\n' "UUID=1 $PWD/A/disk ext4 defaults 0 2" "UUID=2 none swap sw 0 0" > fstab
export LIBMOUNT_FSTAB=$PWD/fstab
check "a disk that is not mounted in a source" unchanged "A/disk is not mounted, but is in the backup" 1 -t bk A
check "unless told" exits 0 rsync-backup --allow-empty -t bk A
check "then it goes" test ! -e bk/A/disk/p
check "one whose backup is empty" exits 0 rsync-backup -t bk A
mkdir bk/disk && echo p > bk/disk/p && echo stale > A/disk/stale
check "one that the source is on, or is" unchanged "is not mounted" 1 -t bk A/disk
for dir in "$PWD/bk" "$PWD"; do
  echo "UUID=1 $dir ext4 defaults 0 2" > fstab
  check "one that the target is on, or is" unchanged "$dir is not mounted" 1 -t bk A
done
mkdir 'bk/A/sp ace'
echo "UUID=1 $PWD/bk/A ext4 defaults 0 2" > fstab
check "or a backup" unchanged "bk/A is not mounted" 1 -t bk A
mkdir "b l" && ln -s "b l" b
for dir in b 'b\040l'; do
  echo "UUID=1 $PWD/$dir ext4 defaults 0 2" > fstab
  check "or one with a blank, as $dir" unchanged "is not mounted" 1 -t "b l" A
done
# In a chroot, / can be no mount
printf '%s\n' "proc /proc proc defaults 0 0" "UUID=1 / ext4 defaults 0 1" > fstab
check "one that is mounted" exits 0 rsync-backup -t bk A "$BASH"
: > fstab
check "an empty fstab" exits 0 rsync-backup -t bk A
unset LIBMOUNT_FSTAB

if unshare -rm true 2> /dev/null; then
  # bound FROM TO WHAT STATUS ARGUMENTS...: with FROM mounted on TO
  bound() {
    local from=$1 to=$2 what=$3 status=$4
    shift 4
    # shellcheck disable=SC2016  # its own
    check "$what" exits "$status" unshare -rm sh -c 'mount --bind "$1" "$2" && shift 2 && exec rsync-backup "$@"' sh "$from" "$to" "$@"
  }
  fresh
  mkdir -p disk bk/A/m bk/other/m bk/mnt && echo p > disk/p
  bound disk bk/A/m "a disk in a backup" 1 -t bk A
  check "is refused" says "something is mounted in"
  bound disk bk/mnt "one in the target" 1 --prune -t bk A B
  check "is not pruned" says "not removed: $PWD/bk/mnt"
  mkdir -p bk/other/m
  bound disk bk/other/m "nor if it is further in" 1 --prune -t bk A B
  check "the disk keeps what it has" test -f disk/p
  bound disk bk/A "a backup that is one" 0 -t bk A
  check "takes it" test -f disk/a -a ! -e disk/p

  fresh
  mkdir -p disk A/m bk/A/m && echo p > disk/p && echo p > bk/A/m/p
  # After either run for it, or the list of it, or after the run for the PATH before it
  for when in '*--delete*/A/*' '*--delete*|*/none/*) ;; */A/*' '*/A/*/none/*' '*/B/*'; do
    stub rsync <<< "$(command -v rsync) \"\$@\"; case \$* in $when) $(command -v umount) '$PWD/A/m' 2> /dev/null ;; esac; exit 0"
    # shellcheck disable=SC2016  # its own
    PATH="$WORK/stubs:$PATH" check "a disk that is unmounted meanwhile" exits 1 \
      unshare -rm sh -c 'mount --bind disk A/m && exec "$1" -t bk B A' sh "$script"
    check "is said" says "A/m was unmounted meanwhile"
    check "and its backup stays" test -f bk/A/m/p
  done
  # So that the second run finds it unmounted
  stub rsync <<< "case \$* in *--delete*/A/*) $(command -v umount) '$PWD/A/m' ;; esac; exec $(command -v rsync) \"\$@\""
  # shellcheck disable=SC2016  # its own
  PATH="$WORK/stubs:$PATH" check "or while it deletes" exits 1 \
    unshare -rm sh -c 'mount --bind disk A/m && exec "$1" -t bk A' sh "$script"
  check "is said, with where it is" says "A/m was unmounted meanwhile, and what was deleted is in $PWD/bk/A/.rsync-backup."
  check "and there it is" test -n "$(find bk/A/.rsync-backup.*/m/p)"
  fresh
  mkdir -p disk A/m bk/A/m && echo p > disk/p && echo p > bk/A/m/p
  stub rsync <<< "$(command -v rsync) \"\$@\"; [ -e '$PWD/once' ] || $(command -v umount) '$PWD/A/m'; : > '$PWD/once'; exit 0"
  # shellcheck disable=SC2016  # its own
  PATH="$WORK/stubs:$PATH" check "nor if something else is below it" exits 1 \
    unshare -rm sh -c 'mount -t tmpfs t A/m && mount --bind disk A/m && exec "$1" -t bk A' sh "$script"
  check "the backup stays" test -f bk/A/m/p
  stub rsync <<< "$(command -v rsync) \"\$@\"; $(command -v mount) --bind '$PWD/disk' '$PWD/bk/B/in'; exit 0"
  mkdir bk/B/in
  # shellcheck disable=SC2016  # its own
  PATH="$WORK/stubs:$PATH" check "what is mounted in the backup meanwhile" exits 1 \
    unshare -rm "$script" -t bk B
  check "is not emptied" test -f disk/p
  for when in '*/A/*' '*--delete*/A/*' '*--delete*/B/*'; do
    fresh
    mkdir disk && echo u > bk/under
    stub rsync <<< "$(command -v rsync) \"\$@\"; case \$* in $when) $(command -v umount) -l '$PWD/bk' ;; esac; exit 0"
    # shellcheck disable=SC2016  # its own
    PATH="$WORK/stubs:$PATH" check "the target's disk is unmounted meanwhile" exits 1 \
      unshare -rm sh -c 'mount --bind disk bk && exec "$1" --prune -t bk A B' sh "$script"
    check "is said" says "the target was unmounted"
    check "and nothing is deleted or written below it" test -f bk/under -a -f bk/A/gone
  done
  fresh
  mkdir -p disk && echo p > disk/p
  # After what is the last look for a PATH
  stub rsync <<< "$(command -v rsync) \"\$@\"; case \$* in *--delete*/B/*) $(command -v mount) --bind '$PWD/disk' '$PWD/bk/other' ;; esac; exit 0"
  PATH="$WORK/stubs:$PATH" check "or in what is pruned" exits 1 unshare -rm "$script" --prune -t bk A B
  check "is not, either" says "not removed: $PWD/bk/other"
  rm "$WORK/stubs/rsync"

  fresh
  mkdir disk
  echo "UUID=1 $PWD/bk/A ext4 defaults 0 2" > fstab
  LIBMOUNT_FSTAB=$PWD/fstab bound disk bk/A "a disk of fstab that is mounted" 0 -t bk A

  fresh
  mkdir -p A/bk t big/bk hm/me 'h b' A/x
  bound A/bk t "a target in its source, by another path" 2 -t t A
  check "is refused, too" says "the target is in 'A'"
  bound bk/A t "a source in the target" 2 -t bk t
  check "is refused as well" says "'t' is in the target"
  bound big A/x "a target in what is mounted in the source" 2 -t big/bk A
  check "is also refused" says "the target is in 'A'"
  HOME=$PWD/hm/me bound hm 'h b' "a target that holds the home directory" 2 --prune -t 'h b' A
  check "has it" says "$home"
  HOME=$PWD/hm/me bound hm bk/A "a backup that does" 2 -t bk A
  check "has it too" says "$home"
  mkdir up && bound B/ bk/A "a backup that is another source" 2 -t bk A B
  mkdir -p par/S par/keep && mkdir bk/S
  bound par bk/S "one that holds its source" 2 -t bk par/S
  mkdir A/in
  bound A/in bk/A "one that is in its source" 2 -t bk A
  check "is refused as such" says "bk/A is in 'A'"
  mkdir B/in && echo mine > B/in/mine
  bound B/in bk/A "one that is in another" 2 -t bk A B
  mkdir -p bk/B/in
  bound bk/B/in bk/A "or in its backup" 2 -t bk A B
  # A blank is \040 in the kernel's list, and the digit is the name's
  mkdir -p 'h 1' real/home/u 'bk/A/d 1' disk
  HOME=$PWD/real/home/u bound real 'h 1' "a name with a blank and a digit" 2 --prune -t 'h 1/home' A
  check "is refused" says "$home"
  bound disk 'bk/A/d 1' "a disk of such a name in a backup" 1 -n -t bk A
  check "is refused, too" says "something is mounted in"
  rmdir 'bk/A/d 1'
  mkdir -p 'r 1/u' t
  HOME=$PWD/r\ 1/u bound 'r 1' t "what is mounted having one" 2 --prune -t t A
  check "is refused as well" says "$home"
  # One that was moved is listed where it was before
  mkdir -p stage in back
  # shellcheck disable=SC2016  # its own
  HOME=$PWD/in/to/u check "a mount that was moved" exits 2 unshare -rm --propagation private sh -c 'mount -t tmpfs t stage &&
    mkdir stage/u && mount -t tmpfs t in && mkdir in/to && mount --move stage in/to && mount --bind in/to back &&
    exec rsync-backup --prune -t back A'
  check "has it as well" says "$home"
  # What covers a mount is what counts
  mkdir -p m/in
  # shellcheck disable=SC2016  # its own
  check "a mount that is covered" exits 2 unshare -rm sh -c 'mount --bind B m/in && mount --bind A m && exec rsync-backup -t m/sub A' sh
else
  echo "SKIP real mounts: no user namespace here"
fi

# ---------- a program that fails, and signals ----------

fresh
stub rsync <<< 'echo "$@" >> calls; exit 11'
stubbed "rsync fails" 1 --prune -t "$PWD/bk" A B
check "each is tried" says "0 backed up, 0 skipped, 2 failed"
check "nothing is pruned" test -f bk/other/o
fresh
real=$(command -v rsync)
stub rsync <<< "case \$* in *--delete*) exit 23 ;; esac; exec $real \"\$@\""
stubbed "its deletion fails" 1 -t bk A
check "before it moved anything" says "'A': not all was copied (status 23)"
fresh
stub rsync <<< "$real \"\$@\"; exit 24"
stubbed "files that went meanwhile" 0 -t bk A
check "are no failure" says "some files went"
check "and what is gone goes" test ! -e bk/A/gone -a -z "$(find bk -name '.rsync-backup*')"
fresh
stub rsync <<< 'exit 20'
stubbed "a signal that rsync alone got" 130 --prune -t bk A B
check "ends the run" says "interrupted: 0 of 2 backed up"
fresh
stub rm <<< 'exit 1'
stubbed "a removal that fails" 1 --prune -t bk A
check "is said" says "not all was deleted: $PWD/bk/A/.rsync-backup."
fresh
stub rm <<< 'exit 1'
stubbed "one of --prune's" 1 --prune -t bk B
check "is, too" says "could not remove $PWD/bk/other"

for signal in HUP:129 INT:130 TERM:143; do
  fresh
  echo c > A/c
  # It signals only the script, and would take long
  stub rsync <<< "echo \$\$ > '$PWD/pid'; kill -${signal%:*} \$PPID; exec sleep 30"
  SECONDS=0
  stubbed "SIG${signal%:*} ends the run" "${signal#*:}" --prune -t bk A B
  check "at once" test "$SECONDS" -lt 15
  check "says how far it came" says "interrupted: 0 of 2 backed up"
  # shellcheck disable=SC2016  # its own
  check "leaves nothing running" bash -c '! kill -0 "$(cat pid)" 2> /dev/null'
  check "and deletes nothing" test -f bk/A/gone -a -f bk/other/o
done
if unshare -rpf --mount-proc true 2> /dev/null; then
  fresh
  stub rsync <<< "kill -TERM \$PPID; exec sleep 30"
  PATH="$WORK/stubs:$PATH" check "the first process of a container ends, too" \
    exits 143 unshare -rpf --mount-proc "$script" --prune -t bk A B
  check "with that path" says "interrupted: 0 of 2 backed up"
  rm -r "$WORK/stubs"
else
  echo "SKIP the first process of a container: no namespace here"
fi
fresh
head -c 3M /dev/zero > A/large
stub rsync <<< "(sleep 1; kill -TERM \$PPID) & exec $real --bwlimit=200 \"\$@\""
stubbed "a real transfer that is interrupted" 143 -t bk A
check "leaves no part of a file" test -z "$(find bk -name '*large*')"
check "and what was to be deleted" test -f bk/A/gone
fresh
mkdir bk/other2
stub rm <<< "kill -TERM \$PPID; exec sleep 30"
SECONDS=0
stubbed "a signal while it prunes" 143 --prune -t bk B
check "ends it at once" test "$SECONDS" -lt 15 -a -d bk/other2
stub rm <<< "kill -TERM \$PPID; exec sleep 30"
stubbed "or deletes" 143 --prune -t bk A B
check "does, too" test "$SECONDS" -lt 15 -a -d bk/other2

finish
