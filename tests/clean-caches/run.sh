#!/usr/bin/env bash
# clean-caches, as installed, and the script itself where a program is a stub.
# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../tools" && pwd)/clean-caches.sh
signature='Signature: 8a477f597d28d172789f06886806bc55'
export HOME=$WORK/home
mkdir "$HOME"

# tagged DIRECTORY...: caches, by their tag
tagged() {
  local d
  for d in "$@"; do
    mkdir -p "$d"
    printf '%s\n# This file is a cache directory tag created by a test.\n' "$signature" > "$d/CACHEDIR.TAG"
  done
}

# ---------- what is evidence ----------

d=$WORK/caches
tagged "$d"/{tagged,tagged/deep,tagged-not/inner} "$d"/$'new\nline' "$d/-dash"
mkdir -p "$d"/{forged,late,nul,link,untagged,node_modules/a/node_modules,bare,dir/CACHEDIR.TAG}
echo 'Signature: something else' > "$d/forged/CACHEDIR.TAG"
echo " $signature" > "$d/late/CACHEDIR.TAG"
printf '\0%s' "$signature" > "$d/nul/CACHEDIR.TAG"
ln -s ../tagged/CACHEDIR.TAG "$d/link/CACHEDIR.TAG"
printf %s "$signature" > "$d/bare/CACHEDIR.TAG"
check "a dry run" exits 0 clean-caches --dry-run --name node_modules "$d"
check "counts what is in a cache with it, a sibling of its name apart" says "6 would be removed, 0 kept, 0 failed"
check "on stdout" test "$(clean-caches -n "$d" 2> /dev/null | grep -c '^would remove  ')" = 5
check "counts" exits 0 clean-caches -n --name node_modules "$d"
check "has a line for each" test "$(grep -c '^would remove  ' "$WORK/.log")" = 6
check "a strange name on one line" says "\$'$d/new\\nline'"
check "and removes nothing" test -d "$d/tagged/deep" -a -d "$d/node_modules" -a -d "$d"/$'new\nline'
check "--quiet" exits 0 clean-caches --quiet "$d"
check "prints the summary alone" test "$(cat "$WORK/.log")" = "5 removed, 0 kept, 0 failed"
check "what is tagged goes" test ! -e "$d/tagged" -a ! -e "$d"/$'new\nline' -a ! -e "$d/tagged-not/inner" -a ! -e "$d/bare" -a ! -e "$d/-dash"
check "a wrong tag, a link and a directory are none" test -d "$d/forged" -a -d "$d/late" -a -d "$d/nul" -a -d "$d/link" -a -d "$d/dir"
check "and the rest stays" test -d "$d/tagged-not" -a -d "$d/untagged" -a -d "$d/node_modules"
check "then there is nothing" exits 0 clean-caches "$d"
check "which is said, and nothing else" test "$(cat "$WORK/.log")" = "no cache directories found"
tagged "$d/root"
check "a directory that is a cache" exits 0 clean-caches "$d/root"
check "goes itself" test ! -e "$d/root"
tagged "$d/twice/x"
check "-n too" exits 0 clean-caches -n "$d/twice"
check "removes nothing" test -d "$d/twice/x"
check "a directory given twice, and one in it" exits 0 clean-caches "$d/twice" "$d" "$d/twice/x"
check "are searched as one" says "1 removed, 0 kept, 0 failed"

# ---------- --name ----------

d=$WORK/names
mkdir -p "$d"/{build,build/build,build-old,rebuild,a/b/build,foo,-x}
check "--name takes a whole name" exits 0 clean-caches --name build --name=foo "$d"
check "at any depth, more than one, and no part" test ! -e "$d/build" -a ! -e "$d/a/b/build" -a ! -e "$d/foo" -a -d "$d/build-old" -a -d "$d/rebuild"
check "a name that looks like an option" exits 0 clean-caches --name=-x "$d"
check "goes" test ! -e "$d/-x"
mkdir -p "$d/foo" "$d/build/build" "$d/file"
touch "$d/file/foo"
check "a file of that name" exits 0 clean-caches --name foo "$d/file"
check "stays" test -f "$d/file/foo"
for name in '*' '?' '[a]' 'fo\o' a/b . .. ''; do
  check "--name '$name' -> 2" exits 2 clean-caches --name "$name" "$d"
done
check "and nothing goes" test -d "$d/foo" -a -d "$d/build"
check "one in a directory of the same name" exits 0 clean-caches --name build "$d/build"
check "goes, and not that directory" test -d "$d/build" -a ! -e "$d/build/build"

# ---------- what is kept ----------

d=$WORK/kept
tagged "$d"/{venv,venv/deep/cache,hand,uv/env} "$d"/{direnv,kas,meltano,pipx,pixi}
mkdir "$d/pixi/conda-meta"
touch "$d/venv/pyvenv.cfg" "$d/uv/env/pyvenv.cfg"
tagged "$d/uv"
for name in direnv kas meltano pipx; do
  sed -i "s/by a test/by ${name/mel/Mel}/" "$d/$name/CACHEDIR.TAG"
done
check "what the tag is no proof for" exits 0 clean-caches "$d"
check "is counted" says "3 removed, 6 kept, 0 failed"
check "is told, with why" says "kept  $d/venv: a Python environment"
check "a conda one too" says "kept  $d/pixi: a conda environment"
check "and by whom" says "kept  $d/meltano: tagged by Meltano"
check "stays" test -d "$d/venv" -a -d "$d/direnv" -a -d "$d/meltano" -a -d "$d/pipx" -a -d "$d/pixi" -a -d "$d/kas"
check "one found twice" exits 0 clean-caches -n "$d/venv" "$d/venv" "$d/venv"
check "is kept once" says "0 would be removed, 1 kept, 0 failed"
check "a cache in it goes, and an environment in a cache" test ! -e "$d/venv/deep/cache" -a ! -e "$d/uv" -a ! -e "$d/hand"
check "named, it goes" exits 0 clean-caches --name venv "$d" "$d/venv"
check "without a word of keeping it" says "1 removed, 5 kept, 0 failed"

# ---------- what is refused ----------

tagged "$HOME" "$HOME/code/target"
check "a tag in the home directory" exits 1 clean-caches "$HOME"
check "is refused" says "it holds a home directory"
check "and a cache in it goes" test -d "$HOME" -a ! -e "$HOME/code/target"
check "nor is one removed by its name" exits 1 clean-caches --name home "$WORK"
check "and it is there" test -d "$HOME/code"
mkdir -p "$WORK/sudo/users/someone"
stub getent <<< "[ \"\$*\" = 'passwd some one' ] && echo 'some one:x:1000:100::$WORK/sudo/users/someone:/bin/sh'"
PATH="$WORK/stubs:$PATH" check "nor is that of who ran sudo" exits 1 env "SUDO_USER=some one" "$script" --name users "$WORK/sudo"
check "for that reason" says "$WORK/sudo/users: it holds a home directory"
rm "$WORK/stubs/getent"
check "who ran sudo is nobody that is known" exits 0 env "SUDO_USER=no such user" clean-caches "$WORK/sudo"
ln -s sudo/users/someone "$WORK/linked"
check "a HOME that is a link" exits 1 env "HOME=$WORK/linked" clean-caches --name users "$WORK/sudo"
check "both are there" test -d "$WORK/sudo/users/someone"
check "no HOME" exits 0 env -u HOME clean-caches "$WORK/names"

for name in / /nix /nix/store /etc /etc/ssl /proc/1 /dev /var /run /bin /boot /lib /lib64 /sbin /sys /usr /usr/bin; do
  [ ! -d "$name" ] || check "$name -> 2" exits 2 clean-caches -n "$name"
done
check "says why" says "it is the system's"
ln -s /etc "$WORK/etc"
check "a link to one -> 2" exits 2 clean-caches -n "$WORK/etc"

d=$WORK/options
tagged "$d/two/x"
check "one bad argument -> 2" exits 2 clean-caches "$d/two" "$d/missing"
check "a file -> 2" exits 2 clean-caches "$d/two" "$d/two/x/CACHEDIR.TAG"
for name in "" -n --name "--name -n $d" "--dry-run=$d" "--quiet=$d" "--paths x $d" "-z $d"; do
  # shellcheck disable=SC2086  # words
  check "a mistake: $name -> 2" exits 2 clean-caches $name
  check "tells of --help" says "--help"
done
check "and nothing is touched" test -d "$d/two/x"
check "-h" exits 0 clean-caches -h
check "--help" exits 0 clean-caches --help
check "is the manual" says "Usage: clean-caches"
tagged "$d/-dir/x"
check "a directory that looks like an option" env -C "$d" clean-caches -q -- -dir
check "is searched" test ! -e "$d/-dir/x"

tagged "$d/line/x" "$d/line"$'\n/x'
check "a name that ends in a newline" exits 0 clean-caches "$d/line"$'\n'
check "is not the one without it" test ! -e "$d/line"$'\n/x' -a -d "$d/line/x"

# ---------- what fails ----------

d=$WORK/stuck
tagged "$d"/{a,b,c}
mkdir "$d/b/locked"
touch "$d/b/locked/file" "$d/b/file"
chmod 500 "$d/b/locked"
chmod 0 "$d/c/CACHEDIR.TAG"
if [ -w "$d/b/locked" ]; then
  echo "SKIP what cannot be removed or read: this user can do both"
else
  check "one that cannot be removed" exits 1 clean-caches "$d"
  check "is counted, and the other goes" says "1 removed, 0 kept, 1 failed"
  check "so is a tag that cannot be read" says "cannot read $d/c/CACHEDIR.TAG"
  check "and what could not be removed" says "could not remove $d/b"
  check "only what cannot be removed is left, with the tag" test "$(ls "$d/b")" = $'CACHEDIR.TAG\nlocked'
  check "so the next run finds it" exits 1 clean-caches "$d/b"
  chmod 700 "$d/b/locked"
  check "and removes it once it can" exits 0 clean-caches "$d/b"
  tagged "$d/locked/x"
  chmod 500 "$d/locked"
  check "one in a directory that cannot be written" exits 1 clean-caches "$d/locked"
  check "keeps its tag" grep -qxF "$signature" "$d/locked/x/CACHEDIR.TAG"
  tagged "$WORK/text"
  echo "# This file is a cache directory tag created by direnv." >> "$WORK/text/CACHEDIR.TAG"
  cp "$WORK/text/CACHEDIR.TAG" "$d/locked/x/CACHEDIR.TAG"
  check "also one that was named" exits 1 clean-caches --name x "$d/locked"
  check "keeps it whole" cmp "$WORK/text/CACHEDIR.TAG" "$d/locked/x/CACHEDIR.TAG"
  chmod 700 "$d/locked"
  check "a tag that cannot be read, and nothing else" exits 1 clean-caches "$d/c"
  check "is not no cache" test "$(tail -n 1 "$WORK/.log")" = "0 removed, 0 kept, 0 failed"
  clean-caches -q "$d/c" > "$WORK/out" 2> "$WORK/err" || true
  check "an error is on stderr, with --quiet too" grep -qF "cannot read $d/c" "$WORK/err"
  check "the summary on stdout" test "$(cat "$WORK/out")" = "0 removed, 0 kept, 0 failed"
  mkdir "$d/unread" && chmod 0 "$d/unread"
  tagged "$d/way"
  mkdir -p "$d/way/shut/me"
  chmod 300 "$d/way/shut"
  check "a home directory behind one that cannot be read" exits 1 env "HOME=$d/way/shut/me" clean-caches "$d/way"
  check "is known too" says "not removed: $d/way: it holds a home directory"
  chmod 0 "$d/way/shut"
  check "or that cannot be entered" exits 1 env "HOME=$d/way/shut/me" clean-caches "$d/way"
  check "is known as well" says "not removed: $d/way: it holds a home directory"
  chmod 700 "$d/way/shut"
  tagged "$d/from/c"
  mkdir "$d/cwd"
  check "from a directory that cannot be entered" env -C "$d/cwd" bash -c "chmod 0 . && clean-caches '$d/from'"
  check "a cache goes" test ! -e "$d/from/c"
  check "a directory that cannot be read" exits 1 clean-caches -n "$d/unread"
  chmod 700 "$d/unread"
fi
chmod -R u+rw "$d"

d=$WORK/long
mkdir -p "$d"
(
  cd "$d"
  name=$(printf '%0250d' 0)
  for _ in {1..17}; do mkdir "$name" && cd -P "$name" 2> /dev/null; done
  tagged .
)
check "a path that is too long for the system" exits 1 clean-caches "$d"
check "is not passed over" says "cannot read"

d=$WORK/cwd
tagged "$d/x/y"
check "from inside a cache" env -C "$d/x/y" clean-caches "$d"
check "it goes too" test ! -e "$d/x/y"

# ---------- what is mounted ----------

d=$WORK/mounted
tagged "$d"/{held,held/inner,free}
mv "$d/held" "$d/held 1"
mkdir "$d/held 1/a"
# shellcheck disable=SC1003  # one backslash, for the \x20 of findmnt
stub findmnt <<< "echo '$d/held"'\x201/a'"'"
PATH="$WORK/stubs:$PATH" check "a cache that something is mounted in" exits 1 "$script" "$d"
check "is refused, by its name" says "not removed: $d/held\\ 1: something is mounted in it"
check "and the others go, one in it included" test -d "$d/held 1/a" -a ! -e "$d/held 1/inner" -a ! -e "$d/free"
PATH="$WORK/stubs:$PATH" check "in a dry run too" exits 1 "$script" -n "$d"
stub findmnt <<< 'exit 1'
PATH="$WORK/stubs:$PATH" check "no list of the mounts -> 1" exits 1 "$script" "$d"
check "and nothing goes" test -d "$d/held 1"
tagged "$d/disk/x" "$d/here"
stub findmnt <<< "echo '$d/disk'"
PATH="$WORK/stubs:$PATH" check "-x" exits 0 "$script" -x "$d/disk" "$d/here"
check "takes a DIR that is mounted itself" test ! -e "$d/disk/x" -a ! -e "$d/here"
tagged "$d/disk/x" "$d/disk/x/y" "$d/here"
PATH="$WORK/stubs:$PATH" check "--one-file-system" exits 0 "$script" --one-file-system --name disk "$d"
check "leaves what is mounted in it" test -d "$d/disk/x/y" -a ! -e "$d/here"
rm "$WORK/stubs/findmnt"

if unshare -rm true 2> /dev/null; then
  tagged "$d/real 1"
  mkdir "$WORK/precious" "$d/real 1/a"
  touch "$WORK/precious/file"
  # shellcheck disable=SC2016  # its own
  check "a real one" exits 1 unshare -rm sh -c 'mount --bind "$1" "$2/a" && clean-caches "$2"' sh "$WORK/precious" "$d/real 1"
  check "loses nothing" test -e "$WORK/precious/file"
  d=$WORK/twin
  mkdir "$WORK/other"
  for users in users "users 2"; do
    # Where it is mounted, and $HOME in there; what is tagged is in each case what holds it
    for from in "$users" "$users/me" "$users/me/deep"; do
      tagged "$d/$users"
      mkdir -p "$d/$users/me/deep"
      [[ $from == "$users" ]] && home=$WORK/other/me || home=$WORK/other
      # shellcheck disable=SC2016  # its own
      check "a home directory in a cache, by another path: $from" exits 1 env "HOME=$home" \
        unshare -rm sh -c 'mount --bind "$1" "$2" && clean-caches "$3"' sh "$d/$from" "$WORK/other" "$d"
      check "is refused" says "it holds a home directory"
      check "and is there" test -d "$d/$users/me/deep"
    done
  done
  d=$WORK/twin2
  tagged "$d/users/me"
  # shellcheck disable=SC2016  # its own
  check "one that is tagged itself" exits 1 env "HOME=$WORK/other/me" \
    unshare -rm sh -c 'mount --bind "$1" "$2" && clean-caches "$3"' sh "$d/users" "$WORK/other" "$d"
  check "stays too" test -d "$d/users/me"
  mkdir -p "$WORK/old" "$WORK/other/me"
  # findmnt lists the first mount too, which the second covers
  # shellcheck disable=SC2016  # its own
  check "one past a mount that is covered" exits 1 env "HOME=$WORK/other/me" \
    unshare -rm sh -c 'mount --bind "$3" "$2/me" && mount --bind "$1/users" "$2" && clean-caches "$1"' sh "$d" "$WORK/other" "$WORK/old"
  check "stays as well" test -d "$d/users/me"
  tagged "$d"
  # shellcheck disable=SC2016  # its own
  check "what holds it, past one" exits 1 env "HOME=$WORK/other/me" \
    unshare -rm sh -c 'mount --bind "$3" "$2/me" && mount --bind "$1/users" "$2" && clean-caches "$1"' sh "$d" "$WORK/other" "$WORK/old"
  check "stays as well, too" test -d "$d/users/me"
  tagged "$WORK/late"
  mkdir "$WORK/late/m"
  stub sort <<< "$(command -v mount) -t tmpfs t '$WORK/late/m' && : > '$WORK/late/m/file'; exec $(command -v sort) \"\$@\""
  # shellcheck disable=SC2016  # its own
  PATH="$WORK/stubs:$PATH" check "what is mounted after the list was made" \
    unshare -rm sh -c '! "$1" "$2" > /dev/null 2>&1 && test -e "$2/m/file"' sh "$script" "$WORK/late"
  rm "$WORK/stubs/sort"
else
  echo "SKIP a real mount: no user namespace here"
fi

# ---------- a program that fails, and signals ----------

# Bash 5.3 can lose the status of a process substitution, about once in a thousand
tagged "$WORK/lost/x"
check "a status that Bash lost" exits 0 env 'BASH_FUNC_wait%%=() { return 127; }' "$script" "$WORK/lost"
check "is not needed" says "1 removed, 0 kept, 0 failed"

stub sort <<< 'exit 2'
PATH="$WORK/stubs:$PATH" check "a sort that fails is not an empty list" exits 1 "$script" "$d"
check "and is named" test "$(cat "$WORK/.log")" = "clean-caches.sh: cannot sort what was found"
tagged "$WORK/gone/a" "$WORK/gone/b"
stub sort <<< "$(command -v rm) -r '$WORK/gone/a'; exec $(command -v sort) \"\$@\""
PATH="$WORK/stubs:$PATH" check "a cache that goes before it is looked at" exits 0 "$script" "$WORK/gone"
check "is none" says "1 removed, 0 kept, 0 failed"
tagged "$WORK/killed"
stub find <<< "$(command -v find) \"\$@\"; kill -9 \$\$"
PATH="$WORK/stubs:$PATH" check "a search that was killed" exits 1 "$script" "$WORK/killed"
check "is not one that ended" says "the search did not end"
check "and nothing goes" test -d "$WORK/killed"
rm "$WORK/stubs/find"
tagged "$WORK/slow"/{a,b}
stub find <<< "case \$* in *CACHEDIR*printf*) sleep 2 ;; esac; exec $(command -v find) \"\$@\""
PATH="$WORK/stubs:$PATH" check "a search that is slower than \$TMOUT" exits 0 env TMOUT=1 "$script" "$WORK/slow"
check "is not cut short" says "2 removed, 0 kept, 0 failed"
rm "$WORK/stubs/find"
# A directory opens, and then cannot be read: as a tag on a bad disk
tagged "$WORK/bad"
stub sort <<< "cd '$WORK/bad' && $(command -v rm) CACHEDIR.TAG && $(command -v mkdir) CACHEDIR.TAG; exec $(command -v sort) \"\$@\""
PATH="$WORK/stubs:$PATH" check "a tag that fails as it is read" exits 1 "$script" "$WORK/bad"
check "is not a wrong one" says "cannot read $WORK/bad/CACHEDIR.TAG"
rm "$WORK/stubs/sort"

d=$WORK/signal
rm=$(command -v rm)
for signal in HUP:129 INT:130 TERM:143; do
  tagged "$d"/{a,b,c}
  touch "$d"/{a,b,c}/file
  # The parent of rm is find, whose parent is the script.
  stub rm <<< "case \$* in */file) read -r _ _ _ script _ < /proc/\$PPID/stat && kill -${signal%:*} \$script ;; esac; exec $rm \"\$@\""
  PATH="$WORK/stubs:$PATH" check "SIG${signal%:*} ends the run" exits "${signal#*:}" "$script" "$d"
  check "after the one that it was at" test ! -e "$d/a" -a -d "$d/b" -a -d "$d/c"
  check "and says how far it came" says "interrupted: 1 of 3 removed"
done
# A shell names the signal that killed a command, and not the status that one chose.
# shellcheck disable=SC2016  # the shell's own
PATH="$WORK/stubs:$PATH" bash -c '"$@"; true' bash "$script" "$d" > /dev/null 2> "$WORK/err"
check "it dies of the signal itself" grep -q Terminated "$WORK/err"

if unshare -rpf --mount-proc true 2> /dev/null; then
  tagged "$d"/{a,b,c}
  touch "$d/a/file"
  # shellcheck disable=SC2016  # its own
  PATH="$WORK/stubs:$PATH" check "nor is it a success for the first process of a container" \
    exits 143 unshare -rpf --mount-proc "$script" "$d"
  check "which leaves the rest too" test -d "$d/c"
else
  echo "SKIP the first process of a container: no namespace here"
fi

# One that its own program removes before its turn
tagged "$d"/{a,b,c}
stub rm <<< "case \$* in */a/CACHEDIR.TAG) $rm -rf '$d/b' ;; esac; exec $rm \"\$@\""
PATH="$WORK/stubs:$PATH" check "one that went meanwhile" exits 0 "$script" "$d"
check "is no failure" says "2 removed, 0 kept, 0 failed"
"$rm" "$WORK/stubs/rm"

tagged "$d"/{a,b,c}
# The parent of find is the process substitution, whose parent is the script.
stub find <<< "read -r _ _ _ script _ < /proc/\$PPID/stat && kill -TERM \$script; exec sleep 20"
SECONDS=0
PATH="$WORK/stubs:$PATH" check "also while it searches" exits 143 "$script" "$d"
check "at once" test "$SECONDS" -lt 15

finish
