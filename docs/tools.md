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

## compresspdf

It tries what keeps the text first, then, under a size cap that needs it, makes images of the pages.
`img2pdf` is a declared dependency so that this choice of assembler, and so the output, is always
the same; `magick` and `convert` are for a script run without the package.

A file that would only grow is copied. Not with `--grayscale`, which asks for another file, nor under
a size cap.

Ghostscript makes an empty PDF of a file it cannot read, and for one protected by a password exits 0
too. So its log must name a page read before the output counts as one. Of a damaged file it keeps
what it could read, and exits 0: the log says so, and the tool repeats it as a warning. It says
nothing of a page whose content is missing altogether, which the format allows.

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

`flash` also refuses a disk that is write-protected, smaller than the image, or in use as swap, where
`persist` turns that swap off.

After the answer the disk is inspected again, as it can be mounted, or replaced by another, while the
question waits. `flash` reads back what it wrote, and compares. It stops if the image has changed
since it started: one still being downloaded would be written further than it is compared. `persist`
formats the partition that was not there before, and refuses if there are two.

`persist` appends the partition Debian's `live-boot` looks for. Other distributions' live images,
NixOS's among them, use other mechanisms.

## sax

LibreOffice only turns the old binary formats into ones that are zip archives; the audio is then
unpacked from those. A presentation that fails is counted, and the batch goes on. That is why it
runs without `errexit`.

A damaged presentation, or a track that ffmpeg cannot read, costs only itself: the run says so, and
exits 0 if the presentation gave any audio. A directory that cannot be read is a failure.

The output is made under a name of its own, and gets the final one once it is whole, or the next free
one: another run can have taken it meanwhile. An interrupted run removes it.

`ffmpeg-full` is there for its decoders, as a presentation can hold any audio. Its encoders are
`libmp3lame`, `flac` and `pcm_s16le`: every build of ffmpeg-full has them.

## timer

A background timer is the script itself, started again under `setsid`, with a file of `KEY=VALUE`
lines under `$XDG_RUNTIME_DIR/timer` that is parsed and never sourced. It sleeps as `sleep N & wait`,
so `--kill` ends it at once: Bash runs a trap only after a command in the foreground returns. The
countdown is computed from the end time at each tick, so a suspended laptop does not put it out.

The file holds when the process started beside its id. An id alone is used again: after a crash or a
reboot, `--kill` would end whichever program had it.

Without `$XDG_RUNTIME_DIR` the files are under `/tmp/timer-UID`, which is refused if it is a link or
another user's: anyone can make that name first, and `--list` deletes a file that it cannot read as a
timer.

The notification never expires on its own. `notify-send --wait` is not used: it blocks its sender.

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
  `-spd` turns that off in 7-Zip; `compressman` and `sax`, which use unzip, escape the name or link
  to it; unrar has no such way, so a RAR with a `*` or `?` in its name is refused.
