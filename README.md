# bashers

Command-line tools in Bash for Linux, each packaged with its dependencies by Nix.

| Tool                                        | What it does                                                                          |
| ------------------------------------------- | ------------------------------------------------------------------------------------- |
| `bin2chd`                                   | Convert cue/bin discs to CHD, deleting a source only once its CHD replaces it         |
| `cargo-hash`                                | Print the `src.hash` of a crates.io crate without building it                         |
| `clean-caches`                              | Remove cache directories, found by their `CACHEDIR.TAG`                               |
| `compressman`                               | Convert games to the compressed format their emulator reads (CHD, RVZ, ZIP), and back |
| `compresspdf`                               | Compress a PDF, to a size cap if asked                                                |
| `flash`                                     | Write a disk image to a USB drive or SD card, and verify it                           |
| `persist`                                   | Add a persistence partition to a USB drive flashed with a Debian live image           |
| `rsync-backup`                              | Mirror a set of paths into a backup directory                                         |
| `sax`                                       | Extract the audio of presentations                                                    |
| `timer`                                     | Countdown timer, in the foreground or the background                                  |
| `typreview`                                 | Preview a [Typst](https://typst.app) document in Zathura, recompiled as it changes    |
| `unzip-files`, `unrar-files`, `untar-files` | Extract every archive in the current directory, each into a directory of its own      |

`<tool> --help` is the manual of each; `typreview` prints its usage when run alone.
[docs/](docs/) says why they work as they do.

**Some of them delete or overwrite.** `flash` rewrites a whole disk, `persist` adds a partition to one, and both ask
first.
`rsync-backup` deletes from the backup what its sources no longer hold: try it with `--dry-run`. So
does `clean-caches` with what it finds: `--dry-run` lists it. `bin2chd` and `compressman` delete a
source once its converted copy is verified; `bin2chd` only does so with `--go`.

## Use them

With [Nix](https://nixos.org/download/) and its flakes, one at a time:

```sh
nix run github:veralvx/bashers#timer -- 25m --background
nix run github:veralvx/bashers#compresspdf -- scan.pdf --target-size 2MB
```

or installed, from a flake of yours:

```nix
{
  inputs.bashers.url = "github:veralvx/bashers";
  inputs.bashers.inputs.nixpkgs.follows = "nixpkgs";

  # in a NixOS module:
  nixpkgs.overlays = [ inputs.bashers.overlays.default ];
  environment.systemPackages = [ pkgs.bashers.timer ];
}
```

The overlay builds them on your own nixpkgs. One dependency is unfree, and there your nixpkgs has to
allow it: [docs/packaging.md](docs/packaging.md#the-unfree-one).

Without Nix, each file of [tools/](tools/) is a script that runs alone, but `unzip-files.sh`, which
goes by the name it is called under. Its dependencies are the `runtimeInputs` of
[nix/packages.nix](nix/packages.nix).

Checked on x86_64 Linux. The packages are there for aarch64 Linux too, evaluated but not built.

## Contribute

[CONTRIBUTING.md](CONTRIBUTING.md) has the setup and the checks, [docs/testing.md](docs/testing.md)
the tests. A vulnerability is reported in private: [SECURITY.md](SECURITY.md).

## License

Either of [Apache License 2.0](LICENSE-APACHE) or [MIT license](LICENSE-MIT), at your option.
