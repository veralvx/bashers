# Why the tools work as they do

What `--help` does not say, and a change would have to keep. `rsync-backup`, `compressman` and
`cargo-hash` have a page each.

## bin2chd

The sources are deleted only when the CHD provably replaces them: `createcd` exited 0, `chdman
verify` passed, the output is not empty, the directory held nothing but the cue and its bins, the
CHD has as many frames as the bins, and it is on the disk. The listing that answers the fourth fails
closed: if `find` cannot read the directory completely, the source stays. Without `--go` it is a dry
run.

- The frames are counted because `chdman verify` compares a CHD with itself. `createcd` drops what is
  past a bin's last whole sector, and a bin without a `TRACK`, and exits 0.
- A disc whose bins cannot be counted (`WAVE`, two sector sizes in one file) is converted, and kept.
- What is deleted is the cue and its bins, by name, and then the directory if it is empty: a file that
  appeared during the conversion stays.
- A cue with no `FILE` or no `TRACK` is refused: chdman never ends on one.

## clean-caches

The evidence is the [tag][cachedir], and not a name such as `target` or `build`, which are also words
for what is not a cache. The signature is checked, in a regular file, as the specification asks.

By the specification, what is in a tagged directory can be made again. Not all who write the tag mean
that: [virtualenv] does it so that the directory is "not meant to be backed up". So these are kept:

- a directory with a `pyvenv.cfg`: an environment, of virtualenv or [uv], those of `uv tool install`
  included. What was installed in it by hand is written down nowhere. uv's tag does not name uv;
- one with a `conda-meta`: what [rattler] makes for pixi and mise, tools that were installed included. The
  words of the tag do not tell it, as rattler's [cache][rattler-cache] gets the same;
- what [direnv] tags, which holds such environments one level down, and Ruby's gems and Go's modules;
- what [kas] tags, the build directory of Yocto, where [devtool] has the sources that one works on;
- what [Meltano] tags, which holds its database;
- what [pipx] tags: the interpreters of what it installed, and, in the same words, the cache of
  `pipx run`, which cannot be told from them.

For the last four, the comment in the tag is read, which the specification says to ignore: nothing else
tells them.

One that is in a cache goes with it: uv's cache and tox's directory have environments that nobody
filled. uv calls it never safe to change [its cache][uv-cache] by hand, so do not do it while uv runs. A
tag that somebody made by hand to keep a directory out of backups cannot be told from uv's.

- A directory that something is mounted in is refused: `rm` would empty what is mounted, and then fail.
  `rm --one-file-system` and `find -xdev` do not see a bind mount of the same file system, so `-x` too
  goes by the list of what is mounted. What is mounted in it after that list was made, `rm` leaves only if it
  is another file system. So a Btrfs subvolume in a cache stays as well, which is said.
- A home directory is known by its path, and by its inode, as `find` meets it also through a bind mount.
  If `find` does not end, nothing is removed: it could have met one. With an overlay, its layers hold files of other inodes: do not
  search the layer that your home directory is in.
- The tag goes last, and only if the rest went. Without it, what is left of a cache would never be
  found again, and the next run would say that there is nothing. It is put back if the directory itself
  cannot go, as when a build still writes in it.
- `--name` is for what has no tag, such as `node_modules`. It takes no pattern: a typo would remove more
  than was meant. A DIR is not removed for its own name: `--name build .` in a `build` would be that.
- The system's directories are compared after links are followed: `/bin` is `/usr/bin` on most.
- A directory and what is in it are counted as one, so that `--dry-run` says what the run will.

Between the search and the removal, who can write in a DIR can put a link in the place of one of its
directories, and `rm` follows it. They can as well tag one. So it is for one's own files.

[cachedir]: https://bford.info/cachedir/
[direnv]: https://github.com/direnv/direnv/blob/master/stdlib.sh
[devtool]: https://github.com/openembedded/openembedded-core/blob/master/scripts/devtool
[kas]: https://github.com/siemens/kas/blob/master/kas/libcmds.py
[meltano]: https://github.com/meltano/meltano/blob/main/src/meltano/core/project_dirs_service.py
[pipx]: https://github.com/pypa/pipx/blob/main/src/pipx/main.py
[rattler]: https://github.com/conda/rattler/blob/main/crates/rattler_conda_types/src/prefix.rs
[rattler-cache]: https://github.com/conda/rattler/blob/main/crates/rattler_cache/src/lib.rs
[uv]: https://github.com/astral-sh/uv/blob/main/crates/uv-virtualenv/src/virtualenv.rs
[uv-cache]: https://github.com/astral-sh/uv/blob/main/docs/concepts/cache.md
[virtualenv]: https://github.com/pypa/virtualenv/blob/main/src/virtualenv/create/creator.py

## compresspdf

It tries what loses the least first, and stops at what fits the cap:

1. the file as it is, then packed anew by qpdf: nothing is lost, form fields and layers included,
   but signatures no longer hold, nor does PDF/A-1, which has no object streams;
2. written anew by Ghostscript: images above 225 DPI go to 150, 1-bit ones above 450 to 300, form fields
   become part of the page, and accessibility tags, scripts and encryption are lost;
3. the same, with images at the highest resolution that fits, from 40 to 225 DPI, 1-bit ones at twice
   it;
4. images of the pages, where the text is lost.

qpdf packs twice, with the streams as they are and compressed again, and the smaller is kept: anew,
an image loses its PNG predictor, and one was 11 times larger for it.

With no cap, it is the smallest of the first two. `--grayscale` begins at the second.

`img2pdf` is a declared dependency so that the choice of assembler, and so the output, is always the
same; `magick` and `convert` are for a script run without the package.

Each search begins at the lowest resolution, the fastest, which says whether any fits. Then each guess
is made on the size growing as the square of the resolution, and the search stops within 3% of the
best if it does grow with it. Ghostscript lowers a 1-bit image, or one with a palette, by whole
factors only, and without smoothing it: one with a palette can look worse than an image of its page.

A cap that nothing meets is a failure, with the smallest PDF it made, or the input if that is
smaller: pages as images can be many times larger than the text they show. A program that fails, as on
a full disk, ends the run: to take that for a PDF that is too large would lower the quality instead.

What a screen shows is what is kept (`-dPrinted=false`): Ghostscript takes a file it writes for a
print, and leaves out the form fields that have no Print flag, and, from pages as images, the notes.
What is only for print goes instead: form fields and, from pages as images, notes and layers. Pages as
images are cut to their crop box, as a viewer does, or what it hides would be back. Pages are not
turned, which `/ebook` does to follow their text.

Ghostscript makes an empty PDF of a file it cannot read, and for one protected by a password exits 0
too. So its log must name a page read before the output counts as one. Of a damaged file it keeps
what it could read, and exits 0: the log says so, and how many pages it read of how many, and the tool
repeats it as a warning. It says nothing of a page whose content is missing altogether, which the
format allows. It complains of a sound file that is encrypted, so it is given one that qpdf decrypted.

The output is written beside its place and renamed: the workspace is usually on another file system,
from which a move is a copy, and a full disk would leave neither the old file nor the new. So its
directory must be writable, and a hard link to the old file keeps the old one. A new file has no
permission that the input lacks, but for its owner, who can read and write it.

## flash and persist

Both take a whole disk and refuse:

- anything but a whole disk or loop device;
- a disk with anything stacked on it (LUKS, LVM, RAID, device-mapper), or a file system mounted
  anywhere but where desktops mount removable drives. These are lists of what is allowed: a list of
  the bad kinds would let the next kind through;
- an answer that does not come from the terminal: it is read from `/dev/tty`, so a pipe cannot
  confirm.

Both ask the kernel too, before the first write: a btrfs of several disks is mounted under the name
of one, and `findmnt` does not name the others.

Both refuse a disk that is write-protected or in use as swap, and `flash` one smaller than the image.

After the answer the disk is inspected again, as it can be mounted, or replaced by another, while the
question waits. `flash` reads back what it wrote, and compares. It stops if the image has changed
since it started: one still being downloaded would be written further than it is compared.

### What persist makes

Each of these systems looks for its changes in its own way, and only when the kernel's command line says
so. An ISO is read-only, so `persist` cannot add that to its menu: it says what to add.
It knows the system by the names at the root of the ISO, which `xorriso` reads without mounting it, and
refuses one that it does not know: a partition that nothing uses would be a false promise.

| At the root           | Started by                | Label          | In the partition          | Source                          |
| --------------------- | ------------------------- | -------------- | ------------------------- | ------------------------------- |
| `/live`               | live-boot: Debian, Kali   | `persistence`  | `persistence.conf`        | [live-boot], [persistence.conf] |
| `/casper`             | casper: Ubuntu, Mint      | `writable`     | nothing                   | [casper]                        |
| `/arch`               | archiso: Arch, CachyOS    | `persistence`  | nothing                   | [archiso]                       |
| `/LiveOS`             | dracut: Fedora, AlmaLinux | `live-overlay` | `overlay/`, `ovlwork/`    | [dmsquash-live]                 |
| `/nix-store.squashfs` | NixOS                     | `live-home`    | `nixos/`, its user's home | [iso-image.nix], [mount-extra]  |

- live-boot and casper look for those labels; the others take any, so it says what the partition holds.
- casper looks for that label since Ubuntu 20.04: 18.04 and Mint 19 wanted another.
- Without the two directories, Fedora's dracut keeps the changes in memory, after a message that can pass
  unseen. The system's `/` takes its SELinux context from the first, so both get that of `/`, as
  [livecd-iso-to-disk] gives them: without it, the services of Rocky 9 are denied what they need.
- The kernel and the initramfs always come from the ISO: one that is upgraded is never started.
- NixOS keeps only `/home`. From 26.05 its initramfs has no driver for ext4, Btrfs or XFS, so the root
  cannot be on the partition, and the store stays in memory. The home is made beforehand, as the
  partition is mounted over the one that the system makes.
- Mint 21.3 and LMDE 6 have both `/live` and `/casper`, one a link to the other: the `boot=` of the menu
  tells which of the two starts.
- `/LiveOS` alone does not tell: the installer of Leap 16 has it too, so the menu must have dracut's
  `rd.live.image`. Void, Solus and Artix are refused, as their menus are not where Fedora's is.
- openSUSE is told from Fedora by its menu, which asks for persistence, and [kiwi] makes a partition for
  it at the first start. Ubuntu's casper makes one too, which it uses for logs until `persistent` is
  given: `persist` then has nothing to make, and says what to add.
- Tails is refused, as its ISO has no partition table. Its menu turns live-boot's persistence off.
- Manjaro is refused: its miso reads `cow_label`, but writes the changes to memory.

Debian 13, Ubuntu 26.04, Mint 22.3, Arch 2026.12, Fedora 45, Rocky 9.9, and NixOS 26.05 and 26.11 were
started twice from such a partition in a virtual machine: what the first start wrote, the second found.

A medium's check that covers its first sectors fails once a partition is added, as they hold the table.
Fedora's menu starts with one by default, and the start [stops][dmsquash-live] when it fails. Not every
menu of its kin has one, so `persist` warns only if this one does.

### How persist makes it

The partition starts after the image and after every other partition, and takes the rest of the disk. The
free space that `sfdisk` finds by itself can be a gap of some KiB between the two.

The file system is written first, into the free space, and the partition added last. So a failure before
that leaves the disk's partitions as they were, and no program sees a partition that is not ready.
`mkfs.ext4 -d` fills it, so it is never mounted. It keeps its journal, as sticks are pulled out. The
empty inode tables, about 2 GB on a stick of 128 GB, are left to the first start, where the kernel writes them
in the background: that is mke2fs's default, and nobody has to wait for it.

The disk is [locked][block-device-locking] meanwhile, so that udev and udisks leave it alone. The number
that the kernel gives each disk when it appears ([diskseq]) tells whether it is still the one that was
shown: it takes Linux 5.15.

`sfdisk` is not given `--force`, which would write to a disk in use, nor `--wipe`, which would erase the
signature of the ISO. In a GPT's protective MBR it empties all entries but the first. Ubuntu has an active
one there, for a [BIOS that wants it][lp-1922342], so it is put back.

[archiso]: https://gitlab.archlinux.org/archlinux/mkinitcpio/mkinitcpio-archiso/-/blob/master/docs/README.bootparams
[block-device-locking]: https://systemd.io/BLOCK_DEVICE_LOCKING
[casper]: https://git.launchpad.net/casper/tree/scripts/casper-helpers
[diskseq]: https://www.kernel.org/doc/Documentation/ABI/testing/sysfs-block
[dmsquash-live]: https://github.com/dracut-ng/dracut-ng/blob/main/modules.d/70dmsquash-live/dmsquash-live-root.sh
[iso-image.nix]: https://github.com/NixOS/nixpkgs/blob/master/nixos/modules/installer/cd-dvd/iso-image.nix
[kiwi]: https://github.com/OSInside/kiwi/blob/master/dracut/modules.d/55kiwi-live/kiwi-live-lib.sh
[live-boot]: https://salsa.debian.org/live-team/live-boot/-/blob/master/components/9990-misc-helpers.sh
[livecd-iso-to-disk]: https://github.com/livecd-tools/livecd-tools/blob/main/tools/livecd-iso-to-disk.sh
[lp-1922342]: https://bugs.launchpad.net/ubuntu/+source/casper/+bug/1922342
[mount-extra]: https://www.freedesktop.org/software/systemd/man/latest/systemd-fstab-generator.html
[persistence.conf]: https://manpages.debian.org/stable/live-boot-doc/persistence.conf.5.en.html

## sax

The tracks are in the order of the slides, which the names of the files do not tell: a presentation's
XML does. In a slide, the order is that of its XML. Media on more than one slide is taken once, at the
first. Media that no slide refers to, as a layout's, comes last, by name.

A `.ppt`, as PowerPoint 97 and later make it, is read by its specification, [MS-PPT]: its sounds are
whole WAV or AIFF files in one list. LibreOffice, which would turn it into a `.pptx`, lost the sound of one that PowerPoint had made, and
is more than half of what the tool would weigh. The list's order is kept, which need not be the
slides'. A `.ppt` can only link to a film. One older than PowerPoint 97 is refused. `gsf` reads the
file that holds the document: 7-Zip refuses many that are sound.

What a file is, is told by its content: a `.pptx` with a password is no zip.

A damaged presentation, or a track that ffmpeg cannot read, costs only itself: the run says so, and
exits 0 if the presentation gave any audio. That is why it runs without `errexit`. ffmpeg goes on past
a damaged part, and exits 0 too, so a track of which it says anything is reported. It does not always
notice: an MP3 cut short says nothing. Nor is all that it says damage: of 2.1 audio made into flac, it
only says that the channels' layout is lost.

Not looked for: sounds inside embedded documents (`.bin`), and one that an animation of a `.ppt` has of
its own, outside the list. Of a video with several audio streams, one is taken, and the run says so.

A track keeps its sample rate and channels, as far as the format has them; WAV is of 16 bits. Joined,
all are made 44.1 kHz and stereo.

The output is made under a hidden name beside its place, and gets the final one once it is whole, or
the next free one: another run can have taken it meanwhile. An interrupted run removes it.

`ffmpeg-full` is there for its decoders, as a presentation can hold any audio. Its encoders are
`libmp3lame`, `flac` and `pcm_s16le`: every build of ffmpeg-full has them.

[MS-PPT]: https://learn.microsoft.com/en-us/openspecs/office_file_formats/ms-ppt/6be79dde-33c1-4c1b-8ccc-4b2301c08662

## timer

The time is `/proc/uptime`'s, the boot's: it goes on while the computer is suspended, and does not
jump when the clock is set, as after a boot by the network. The time of day that a timer ends is
only shown. `date` finds no midnight on some days (Cairo's, in April), so the days until then are
counted by the offset from UTC.

A background timer is the script itself, started again with the same options in a session of its own.
It says one line once it runs, which the command prints; with none, it did not start. It lets go of the
caller's files, as a lock would be held for as long, and of its directory.

A timer has a file in `$XDG_RUNTIME_DIR/timer`, named by its id, and holds a lock (`flock`) on it.
The lock ends with the process, so a file without one is a dead timer's, and its id is free. The
process's id could be another program's by then, or be another's in a container that shares the
directory, so `--kill` signals it only if it started when the file says. Only who holds the lock
deletes the file: the runtime directory goes with a logout and the timer does not, so another can
have its id. That timer is not listed any more. A file that is not in the format is left alone.

It waits by a `read` with a timeout, of a pipe that nobody writes to: a signal ends that at once, and
Bash runs a trap only after a program in the foreground returns. `systemd-run --on-active` would need a
user manager, and its timers stand still while suspended; `at` counts in minutes and needs a daemon.

Without `$XDG_RUNTIME_DIR` the files are under `/tmp/timer-UID`, which is refused if it is a link or
another user's: anyone can make that name first.

`notify-send` and `pw-play` are stopped after 5 seconds, as they wait for a server that does not
answer, or has no device; without a server there is no notification, and nothing is said. GNOME
takes the notification off the screen after a few seconds, whatever it asks for: only a critical one
stays, and that would show over a film too. `notify-send --wait` would block until the notification
is dismissed. The bell of a background timer is silent without PipeWire: it has no terminal.

## typreview

`typst watch` writes to memory (`/dev/shm`, else the runtime directory, else `/tmp`), and Zathura
shows it. Closing the window ends the watcher. SIGHUP, SIGINT or SIGTERM ends both and removes the
directory.

Of a document's `#link`s, one to the web opens in the user's browser. One to a file opens in a second
Zathura, so it has to be a PDF or another format that Zathura reads, and by its absolute path: MuPDF
makes `file://notes.pdf` of `notes.pdf`, which names no file, wherever the PDF is.

SIGKILL cannot be caught, and an editor may end a task with it: Zed sends it a tenth of a second
after SIGTERM when it closes a terminal. So the directory goes before the wait for Zathura and
`typst`, and a run also removes what earlier ones left. It locks its own directory and then marks it
with a file, and `typst` and Zathura hold the lock with it: a marked directory that is not locked is
nobody's. If SIGKILL ends the script alone, `typst watch` goes on, and keeps its directory.

## unzip-files, unrar-files, untar-files

One script under three names, as three files would drift apart. It never writes into a directory that
exists, checks each archive before it creates anything, stops at the first failure, and calls it an
error when nothing matches. It extracts with paths, into a hidden directory beside the final one,
which gets its name once it is whole.

- The outermost extension decides: `foo.tar.7z` is 7-Zip's, not tar's.
- Only regular files count: extracting `foo.tar.7z` leaves a directory named `foo.tar`.
- `unrar-files` uses `unrar`: the free 7-Zip has no RAR decoder.
- `unzip-files` uses 7-Zip itself, not p7zip, which lacks years of its security fixes. It refuses an
  archive with a link that goes up (`../`), even to a file of the same archive, since CVE-2025-55188.
- It extracts into a relative path: 7-Zip replaces a `*` in its `-o` with the archive's name.
- 7-Zip, unzip and unrar take the archive's own name for a pattern, and read whichever file matches.
  `-spd` turns that off in 7-Zip; `compressman`, which uses unzip, escapes the name; unrar has no such
  way, so a RAR with a `*` or `?` in its name is refused.
