# Contributing to `bashers`

Thank you for considering contributing to `bashers`!

## Prerequisites

**[Nix](https://nixos.org/download/)** with its flakes. `nix develop` gives every other tool, at the
versions `flake.lock` pins: just, jq, ShellCheck, shfmt, ruff, ty, actionlint, zizmor, lychee,
dprint, cocogitto (`cog`), git-cliff, nixfmt, nixf-diagnose and deadnix. Only `just
release` needs one more, `gh`, signed in. The suites run in Nix's sandbox, which brings what the tools
need: the first run downloads some gigabytes, ffmpeg and Dolphin among them.

## Setup

1. Fork this repository and create your branch from `main`.
2. Clone your fork:

```sh
git clone https://github.com/<you>/bashers && cd bashers
```

3. Optionally, `just install-hooks`: `.githooks/` then checks the shell, the Python, the Nix, the
   workflows and dprint before each commit, the message as a Conventional Commit, and every pushed
   commit's message before a push. They need `nix develop`'s tools on `PATH`; `git config --unset
   core.hooksPath` turns them off.

## Development Workflow

Before you start, read [AGENTS.md](AGENTS.md): it applies to human and AI-assisted contributions
alike.

1. The [Conventional Commits](https://www.conventionalcommits.org/) specification is enforced on
   every commit. A commit's subject is its changelog entry, so write it for the tools' users.
2. Run the checks. The `justfile` runs the workflows' commands:

```sh
just checks              # every check but the virtual machine's, the flake's last
just test [suite ...]    # the suites, or these
just vm-test             # flash, persist and rsync-backup on real disks: after a change to one
just coverage            # the lines the suites run
just shell-check         # shellcheck and shfmt, the justfile's recipes too
just python-check        # ruff and ty
just nix-check           # nixf-diagnose and deadnix
just links [--offline]   # lychee over the files git tracks
just format              # every formatter the checks hold the files to
```

`just` alone lists the recipes.

## Creating a Pull Request

1. Make sure `just checks` passes.
2. Open a pull request against `main`, titled as a conventional commit: a squash merge makes the
   title its commit (CI checks it). Describe the problem it solves, and link its issue
   (`Fixes #123`), if any.
3. Wait for a maintainer's review.

## For maintainers

`just release <major|minor|patch>` cuts a release from a clean `main`: the changelog, the commit, the
tag, the push. `release.yml` makes the GitHub release of it. `just changelog --unreleased` previews
the changelog.

`flake.lock` moves by Dependabot, monthly, or by `nix flake update`; the dprint plugins by
`just dprint-update`.

The repository's settings, once:

- **Allow auto-merge**, and a rule on `main` that requires a pull request and these checks: `nix
  flake check`, `flash and persist on real disks`, `Check Conventional Commits`, `dprint check`.
  `dependabot-automerge.yml` merges what they pass: without required checks, it merges what nothing
  checked. Let admins bypass the rule: `just release` pushes to `main`.
- **Private vulnerability reporting**, which SECURITY.md sends people to.
