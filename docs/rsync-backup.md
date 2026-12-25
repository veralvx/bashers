# rsync-backup: why it works as it does

`rsync-backup --help` says how to use it. This is the reasoning: what it deletes, what it refuses to,
and what of rsync(1) that rests on.

## What it deletes

**It deletes by design, and the whole shape follows from one line of
rsync(1)**: `--delete` removes extraneous files *"only for the directories
that are being synchronized"*. Each source is paired with `<target>/<basename>`
and deletion is scoped to that pair — a sibling directory in the target is
untouched no matter what the sources say.

**Which is why extraneous top-level entries are reported and not removed.**
"The target must match the sources" reads two ways, per-pair and
whole-directory, and they differ exactly where it matters: point `--target`
one level too high — `/media/x/stick` instead of `/media/x/stick/backup` —
and the whole-directory reading wipes the rest of the stick while the
per-pair reading does nothing. Whole-directory is available as `--prune`,
off by default.

## An empty source

**`--allow-empty` guards the way an rsync backup usually destroys data.** A
source that is a mount point whose filesystem is not mounted is present,
readable and *empty* — rsync does as told and the backup of it is deleted.
Nothing else catches it: the path exists, so the missing-source warning stays
quiet, and it is one pair among several, so the nothing-synced check does too.
The rule is narrow: refuse only when the source has no entries at all **and**
the target already has some. Deliberate emptying is one flag away and loud.

## What else it refuses

- **A home directory as the target, or one that holds it**, however it is spelled: `--prune` would
  remove what matches no source. `$HOME`'s, and those of `/etc/passwd`: under `sudo`, `$HOME` is
  root's.
- **An exclusion that matches everything** (`*`, `/**`, `***`, `./`), or that rsync takes for a filter
  rule (`- *`, `!`). An excluded path is deleted from the backup too, so it would empty it. A class
  that matches nearly everything, such as `[!x]*`, is not recognised: try it with `--dry-run`.
- **Two sources whose names the target takes for one**, as FAT does `music` and `Music`: the second, and
  from the next run on both, also when one of them is missing.
- **An entry of the target that is a symlink.** rsync follows it, and would delete where it leads.

Sources are resolved first. rsync copies a link to a file as a link, which backs up nothing, and takes
a relative `a: b` for a path on the machine `a`.

## How it calls rsync

Three further decisions worth knowing: **`--delete-delay`**, because rsync
computes the deletions during the transfer and applies them after it
completes, so an interrupted run deletes nothing — the same guarantee
`--delete-after` gives without forcing its non-incremental recursion.
**No `-x`**, deliberately: a btrfs home directory can hold subvolumes, each with
its own `st_dev`, which one-file-system would silently skip and call the backup
complete.
And **`-rt --modify-window=1` instead of `-a` on a target that cannot hold
Unix metadata** — vfat, exfat, ntfs — detected with `stat -f`. `-a` on a USB
stick otherwise buries a good backup in chown failures; `-l` fails on every
symlink, since those filesystems cannot store one; and without the modify
window *every run re-copies everything*, because rsync(1) notes FAT
"represents times with a 2-second resolution" and at the default window of 0
no timestamp ever compares equal.

## Cancelling

**Cancelling stops the run, not one pair.** Without a handler, Ctrl+C reaches
rsync — the terminal signals the whole foreground process group — rsync exits
20, and the loop would treat that as a failed pair and move to the next: one
interrupt needed per remaining path, and `--prune` afterwards against a
target the cancelled sync never finished filling. Both arrival paths are
covered, because they can happen independently: a trap on `INT`/`TERM`/`HUP`
for the signal the script sees, and rsync's exit 20 for the signal only rsync
sees. Either way it starts no further pairs, suppresses `--prune`, stops the
prune loop too if that is where the signal landed, and says how many of how
many completed. Exit is `128+n` — 130 for `INT`, 143 for `TERM`, 129 for
`HUP`.

**Verifying this is itself a trap**, worth knowing before trying: launching
the script with `&` from a *non-interactive* shell makes the handler a no-op,
because POSIX requires an asynchronous subshell started without job control
to ignore `SIGINT`, and bash cannot trap a signal that arrived ignored. The
run then looks deaf while rsync still dies with exit 20 — rsync installs its
own handler and overrides the inherited `SIG_IGN` — which reads exactly like
a broken trap. `set -m` in the test shell restores it. Tearing down mid-transfer is left to rsync,
which already does it well — `--delete-delay` means nothing has been deleted,
and without `--partial` the half-written file is removed rather than left
looking whole.

**`--verbose`/`-v`** lists every file transferred, and is the only thing that
makes `--human-readable` mean anything — which is why that flag is added here
and not unconditionally.

## Exclusions

**`--exclude PATTERN`** is repeatable and passed to rsync unchanged, so a
pattern without a slash matches at any depth and a leading slash anchors it
to the source. It has **no short form** on purpose: rsync's own `-x` is
`--one-file-system`, which this script never passes, and binding `-x` to
something else would mislead exactly the audience most likely to try it.
**An exclusion is authoritative for the target too.** By default it would not
be: rsync(1) says an exclude has both a server-side effect (hiding files from
the file list) and a receiver-side one (**protecting** them from `--delete`),
so a directory excluded today would stay in the backup forever if an earlier
run had copied it — and stay *invisibly*, since the extraneous-entry report
only inspects top-level names while such a leftover sits inside a pair. That
contradicts the tool's contract that the sources decide what the target holds,
so `--delete-excluded` is passed whenever an exclusion is in play, with
`--info=DEL` so the removals are announced rather than silently batched at the
end by `--delete-delay`.

Three things bound the sharper edge. Deletion is **scoped per pair**, so a bad
pattern can empty at most that pair's directory and never another's — verified.
Catch-all patterns (`*`, `**`, `/`, `/*`, `.`, `**/*`) are **refused at parse
time**: with no `--include` in this script they can only mean *send nothing*,
which paired with deletion means *empty this backup*. And an **interrupted run
still deletes nothing**, because `--delete-delay` computes removals during the
transfer and applies them only after it completes — checked with a signal
landing mid-transfer while a deletion was pending.

A **third** protection comes from rsync itself and is why `--ignore-errors`
is deliberately absent: that flag means *"delete even if there are I/O
errors"*, so the default kept here **skips deletion entirely** when the sender
could not read part of the tree. Observed directly — an unreadable
subdirectory yields *"IO error encountered — skipping file deletion"*, and the
pair transfers what it can while deleting nothing. The three layers cover
different failures and none subsumes another: a source present but unmounted,
a run that found no source at all, and a source readable only in part.

**A pattern applies to a pair's *contents*, never to the pair itself.** For a
directory source the transfer root is the pair, so `--exclude code` against
the `code` pair leaves it intact and only removes a nested `code/code` —
anchoring it as `/code` means the same. To stop backing a path up, drop it
from `--paths`; excluding it will not.

**A file source is the exception**, because a single-file transfer puts the
file itself in the list: excluding it by name transfers nothing, and its
existing copy in the target *stays*, there being no directory sync for
`--delete-excluded` to act in. That is the one place where an exclusion is
not authoritative for the target, and it is rsync's behaviour rather than a
choice made here.

The first run after adding an exclusion to an established backup can therefore
remove a great deal. Preview it with `--dry-run`, which itemises the deletions
without performing them.

## Caches

**`--exclude-caches`** is the only exclusion the script decides for itself,
and it decides on evidence rather than a name. A directory is skipped when it
holds a `CACHEDIR.TAG` whose first 43 bytes are the Cache Directory Tagging
Specification's signature — which cargo writes into `target/`, as do
fontconfig and Mozilla. Name-matching was rejected: `target` is a Rust build
directory and also an ordinary word for a folder of things you are aiming at,
and the spec says outright that the signature exists to stop an unrelated
`CACHEDIR.TAG` from *"causing valuable data not to be backed up"*. Tested
against exactly that — a directory with a mis-signed tag is backed up in
full. The exclusions are computed per pair, since each is anchored to its own
transfer root.

**`.gitignore` is deliberately not consulted**, though rsync can read one via
`--filter=':- .gitignore'`. Git's `!foo` un-ignores `foo` and rsync has no
such rule — it reads a pattern for a file literally named `!foo`, so a
deliberately un-ignored file stays out of the backup. And the intent is wrong
regardless: `.gitignore` answers *"what should not go in a shared repo"*,
which routinely means `.env` files and credentials — the irreplaceable things
a backup exists for.

## Exit status and refusals

**Exit status is documented in `--help` and verified against it**: `0` all
pairs handled, `1` a pair failed or was refused, `2` the run was rejected
before anything was touched, `130`/`143` interrupted. That distinction is what a cron entry needs —
`2` means the invocation is wrong and will stay wrong, `1` means this run
had a problem.

Refuses, before touching anything: a target of `/` or `$HOME`, a target
inside a source or a source inside the target, a **source** of `/`, two
sources sharing a basename (they would map to one directory and the second
would erase the first), and a value that looks like another option —
`--target --prune` with the target forgotten would otherwise create a
directory called `--prune`. `--dry-run` is inert, including the target's
creation.
