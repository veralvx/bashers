# Packaging

`nix/packages.nix` makes each script a
[`writeShellApplication`](https://nixos.org/manual/nixpkgs/stable/#trivial-builder-writeShellApplication).

## What that gives

- **The dependencies are there, at the lock's versions.** `runtimeInputs` puts them ahead of `PATH`.
  The scripts keep their own checks (`command -v ...`) for whoever runs one without Nix.
- **ShellCheck runs in the build**: a tool it rejects does not build.
- **`set -euo pipefail`**, unless the package says otherwise. Drop `errexit` only for a script that
  handles its errors itself, and say so there: `sax` is the one that does.

A script must never set `PATH`: that line would run after the wrapper's, and hide the dependencies.

## A missing dependency

Nothing in the build sees one: ShellCheck does not look commands up, and the script is not run. With
`inheritPath = false` the caller's `PATH` is dropped, so the tool fails wherever it runs, and not only
on the machine that lacks the command. Behind a `2> /dev/null` it fails without a word: check those
twice. The suites that run the installed commands find what they reach.

`bin2chd`, `compressman`, `clean-caches` and the extractors keep the caller's `PATH` behind
their own. So does `typreview`: Zathura opens a document's links with the user's `xdg-open` and
browser.

## The unfree one

`unrar` (`compressman`, `unrar-files`) is unfree. The flake's own packages allow it by name. Through the overlay, your nixpkgs decides:

```nix
nixpkgs.config.allowUnfreePredicate = pkg: lib.getName pkg == "unrar";
```

## The systems

Linux, x86_64 and aarch64: the tools use util-linux, systemd and `/proc`. CI builds and tests x86_64,
and only evaluates aarch64.
