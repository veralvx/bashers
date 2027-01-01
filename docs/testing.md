# Testing

```sh
just test                # every suite, in Nix's sandbox
just test timer sax      # these
just vm-test             # flash, persist and rsync-backup, on the disks of a virtual machine
just coverage            # which lines the suites run
just checks              # all but the virtual machine
```

## The suites

`tests/<name>/run.sh` is a Bash script that prints a line for each check and fails if one did.
`tests/lib.sh` holds what they share; `compressman`'s and `disk-tools`' have their own.
`nix/suites.nix` says what each finds on `PATH`:

- **the installed command**, where nothing has to be replaced: `clean-caches`, `compresspdf`,
  `extractors`, `rsync-backup`, `sax`, `timer`;
- **the script itself**, where a stub stands in for a program: the package's own, ahead of `PATH`,
  would hide it. `bin2chd` and `compressman` (`chdman` made to fail), `cargo-hash` (crates.io),
  `typreview` (Zathura's window). `clean-caches`, `compresspdf`, `rsync-backup`, `sax` and `timer` have cases
  of it too.

The `starts` check starts every command with an empty environment, and `typreview` on a document,
as its suite would not miss Zathura.

Not covered: `clean-caches` on a real mount, and as the first process of a container, where the builder
allows no namespaces, on a Btrfs subvolume, under a real sudo, in `/usr/local`, in a directory that others
change meanwhile, and in a locale whose order is not that of the bytes; `rsync-backup` on exFAT by FUSE, on
a network file system, on a full disk, with a real autofs, in a chroot, under a real sudo, with a directory
service, and where others change the target meanwhile; `sax` on a `.ppt` that is for PowerPoint 95 too, on a
track past 4 GiB, and on a full disk; `timer`'s notification and sound, with a real server, a suspend,
another user's directory in `/tmp`, 9999 timers, and the id that is given up while another timer claims it;
`typreview` in the real Zathura, whose links need the caller's `PATH`, without a `/dev/shm`, and beside
another user's directories; `compresspdf` past 9999 pages, on a full workspace, with ImageMagick, on images
of more pixels than a JPEG or img2pdf takes, and beside another user's directories; `cargo-hash` against the
real crates.io; a disk replaced while a tool asks; a stick that lies about its size or its writes; file
systems that cannot hold what ext4 does, such as FAT, but for `rsync-backup`. Of `flash`: the lock of
another process, a mount in another namespace, an image on a device above the target, an empty image, an
`umount` that fails. Of `persist`: the start of a live system from what it makes, which was tried by hand
([docs/tools.md](tools.md#what-persist-makes)), the lock of another process, a kernel without diskseq,
sectors of 4 KiB, a disk past 2 TiB, a table of another kind or with absurd sizes, an ISO or a partition
that cannot be read, a partition that another program makes while it asks, an `umount` or a label for
SELinux that fails, a signal while it adds the partition, and a run without root.

The cases of `clean-caches` and `rsync-backup` with real mounts, and as the first process of a container, are
skipped where namespaces are not allowed. `just vm-test` runs those of `rsync-backup`.

Adding a stub or a fixture:

- A builder has no `/usr` and no `/bin/bash`. A stub that is executed names its interpreter by its
  resolved path, and calls the real program by the one that `command -v` gave before the stub joined
  `PATH`.
- Root ignores a file's mode, and a builder is not root: a fixture that nobody may read passes only
  for root.
- A program that the script calls belongs to its package's `runtimeInputs`, not only to the suite's
  `path`: listed there alone, the suite passes and the package lacks it.

A suite runs outside Nix too, on the scripts, if the programs it needs are on `PATH`:

```sh
tests/cargo-hash/run.sh
```

## The virtual machine

`tests/disk-tools/run.sh` and `tests/rsync-backup/disks.sh` overwrite `/dev/vdb` and `/dev/vdc`: never run
them by hand. They are `vmTests`, not a check, as that wants KVM. Without it, some minutes, and Nix has to
be told to go on:

```sh
nix build .#vmTests.x86_64-linux.disk-tools -L --option system-features "kvm nixos-test"
```

`mount` takes a disk's type from udev's database. After it makes a file system, each suite waits until
udev has read the disk again: without that, one was sometimes mounted as what it held before.

## Coverage

[kcov](https://github.com/SimonKagstrom/kcov) counts the lines of each tool that its suite ran. It is
not a check: it counts lines and not branches, and a line that ran is not a line that was tested. Use
it to find what no test reaches. `flash` and `persist` are not in it.
