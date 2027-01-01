# rsync-backup: why it works as it does

`rsync-backup --help` says how to use it. This is the reasoning: what it deletes, what it refuses, and
what of rsync(1) that rests on.

## What it deletes

**Only in `DIR/NAME`.** rsync deletes only in the directories that it synchronizes, and each PATH has one
of its own. What else is in the target is listed, and deleted with `--prune` alone: with a `--target` one
level too high, `/media/stick` for `/media/stick/backup`, that would be the rest of the stick. `--prune`
deletes nothing if a PATH failed or is missing, as its backup may be there under another name.

**Only after all was copied, in a second run of rsync.** In one run, rsync deletes though a file could not
be written, with each of its `--delete` options, and with most of them though one could not be read. If
such a file was moved, its backup under the old name goes, and it was the only one. So the first run has no
`--delete`, and the second follows if that one's status was 0, or 24, for files that went meanwhile. The
second has little to copy, and its time is that of the listing.

- To put a file or a link where a directory is deletes that directory too, as when a directory was moved and
  a link left in its place. So the first run leaves those out.
- The second then copies them, and can fail. So it moves what it deletes to a `.rsync-backup.*` in
  `DIR/NAME` (`--backup-dir`), which is deleted once it has ended well. After a failure or a signal it stays,
  and the next run that ends well deletes it, as anything that the PATH does not have.
- The second deletes before it copies (`--delete-during`). On a target that ignores case, `a` that is now
  `A` is found there, and not copied; to delete `a` after that would delete both.
- What has the same name is replaced at once, in the first run: a mirror has one version of each file.
- A disk that is too small for the old and the new at once is an error, and keeps the old.
- So is a file that is written while it is read: nothing is deleted until a run has found none.
- `--dry-run` opens no file, and so does not see that one cannot be read.
- Who is not root cannot delete in a directory without `w`, as those of Go's module cache. So the backup's get
  it, and rsync gives them the modes of the source again.

**What is excluded is deleted too** (`--delete-excluded`). To rsync an exclusion also protects what is in
the backup, which then stays there for ever, unseen. So a pattern that matches everything is refused (`*`,
`/**`, `***`, `./`), and what rsync takes for a rule (`- *`, `!`). A class that matches nearly everything,
such as `[!x]*`, is not recognised. An exclusion is for what is in a directory: a PATH that is a file is
copied in any case.

## What is not mounted

A disk that is not mounted looks like an empty directory, and to copy that deletes its backup.

- **The target has to exist.** To create it would fill the system's disk if the stick is not there.
  [rsnapshot](https://raw.githubusercontent.com/rsnapshot/rsnapshot/master/rsnapshot.conf.default.in)'s
  `no_create_root` is for the same.
- **An empty PATH** whose backup is not empty is refused without `--allow-empty`.
- **A disk of `/etc/fstab` that is not mounted**: in a PATH, if the backup has something there; or if the
  target is on it. What fstab does not list, such as a vault or an encrypted disk that a desktop opens, is
  seen only if the PATH itself is empty.
- **A disk that is unmounted while the script runs**, or another in its place: it looks again before each
  PATH, before it deletes, and before what it deleted goes for good: if a disk went meanwhile, that stays in
  the `.rsync-backup.*`, until the next run that ends well. The target is kept open from the start, and its
  path has to lead there still. What autofs mounts may come and go.

## What is mounted

rsync deletes through a mount, and so would `--prune`. A backup in which something is mounted is refused,
and such an entry is not pruned. `DIR/NAME` itself can be a mount.

A PATH in the target, a target in a PATH, and a target that holds a home directory are refused before
anything is done. The same directory can have several paths, by bind mounts or a second mount of a Btrfs
disk, so the script compares not paths, but the file system and the path in it, as
[/proc/self/mountinfo](https://man7.org/linux/man-pages/man5/proc_pid_mountinfo.5.html) has them. What
mount a path is on follows from the IDs there and not from the order, which `mount --move` leaves. The home
directories are `$HOME`, that of who ran sudo, and those of all users that are not the system's.

No `--one-file-system`: a home directory can have Btrfs subvolumes, each with a device of its own, and they
would be missing in the backup without a word.

## Names

The name in the target is the last part of the PATH as it was given. With that of a link's target, the
backup would change its name when the link is changed, and a link that is gone could not be told from
another PATH. What the link leads to is copied: the link alone is no backup.

Refused are two PATHs of one name; two that the target takes for one, as FAT does `music` and `Music`; a
PATH with two such names in it, as one is lost, which is seen after the copy and not by `--dry-run`; and a
`DIR/NAME` that is a link, as rsync would delete where it leads. That two names have one inode in the
target says nothing, for hard links have that too; so they count as two if the target lists both.

If the target ignores case and a directory `x` became a file `X`, each run fails, and deletes nothing, until
the directory is deleted from the backup by hand.

## How it calls rsync

- **`-aHS`**, and on FAT and exFAT **`-rt --modify-window=1`**: they have no owners, modes or links, so each
  run would fail, and FAT's times are of two seconds, so each would copy all again. An exFAT disk that is
  mounted by FUSE is recognised by udev's database, and without that each run fails.
- **Without ACLs and extended attributes**: rsync fails on each file if the target cannot store them, and
  which can is not known before.
- **A file of the same size and time is the same**, as always with rsync. A backup that was damaged and
  kept both is not repaired.
- **`--modify-window=-1`** if the backup has times with nanoseconds: by default rsync compares whole seconds,
  and a file that changed twice in one, and kept its size, would stay as it was. What the target stores is
  seen in the files there, as its type does not say it: ext4 has both. NTFS (units of 100 ns), FAT and exFAT
  are left with the seconds, and such a change is missed there. One time in a hundred, a backup of a single
  file looks as if it were on NTFS.
- **Hard links that are none any more** in the source, with the same content, stay links in the backup, and
  so share the mode of one of them. It is how rsync's `-H` works. And if one of the links to a file without `w`
  is deleted, the others have it in the backup until the next run.
- **Without `$HOME` and `RSYNC_*`**: an alias in `~/.popt` or a variable could add options, such as another
  `--exclude`. `/etc/popt` is the administrator's, and is read.

## Signals

rsync runs in the background, and the script waits for it: else Bash would handle a signal only after the
transfer. It passes the signal on, rsync removes the file that it was at, and the script ends by the same
signal, without another PATH and without `--prune`. rsync's status 20 is a signal that it alone got, and
counts as a Ctrl-C.

rsync heeds a SIGHUP or SIGINT also if it was started with that ignored, so `nohup` does not protect a
backup: use `setsid` or `systemd-run`. As the first process of a container, the script heeds a signal only
while rsync or `rm` runs.

The lock is the target directory itself, for a file in it would be in the way of `--prune`. Some network
file systems [cannot lock](https://man7.org/linux/man-pages/man2/flock.2.html): then it warns and goes on.

## Caches

`--exclude-caches` leaves out a directory if its `CACHEDIR.TAG` starts with the signature of the
[specification](https://bford.info/cachedir/), as Cargo and fontconfig write it, and not by a name: `target`
is a word for other things too.

`.gitignore` is not read. rsync has no equal to its `!name`, and it says what does not belong in a shared
repository, which is often what has no other copy, such as an `.env`.
