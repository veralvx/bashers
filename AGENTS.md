# AGENTS.md

Repository rules for `bashers`. These apply to every contributor, human or AI-assisted. The tools, the
checks and the release are [CONTRIBUTING.md](CONTRIBUTING.md)'s.

## 1. Where things are

- `tools/<name>.sh`: a tool, one file that runs alone.
- `nix/packages.nix`: its package, its dependencies ([docs/packaging.md](docs/packaging.md)).
- `tests/<name>/run.sh`: its suite; `nix/suites.nix`: what the suite needs
  ([docs/testing.md](docs/testing.md)).
- `docs/`: why the tools work as they do. `--help` says how to use them.

A new tool is all of these, and a line of the README's table.

## 2. The tools

- **They delete and overwrite: refuse when in doubt.** Check the input, prove the copy, then delete. A
  listing that failed is not an empty one.
- **What a tool does is its interface**: options, exit statuses, what it prints. A change that breaks a
  use of it is a breaking change (section 6).
- **Never set `PATH` in a script**, and declare every command it calls in `runtimeInputs`: nothing in
  the build finds a missing one.
- **Use the program that fits the task best**, a GNU or Linux one included, even if it is a new
  dependency: work around its absence only if it was tried and is no better. Then declare it.
- **`set -euo pipefail`**, unless the script handles its errors itself and says so.

## 3. Tests

A fix comes with a test that fails without it: run it before the fix, then after. A test runs the
installed command unless it must put a stub in place of a program. What has no test is named in
docs/testing.md.

## 4. Formats

Shell is formatted by shfmt (`.editorconfig` holds its style) and passes ShellCheck, a justfile's
script recipe included. The Python is ruff's, with every rule on (`ruff.toml`), and ty's; the Nix
nixfmt's, and passes nixf-diagnose and `deadnix -L`; the justfile just's own; the Markdown and TOML
dprint's. `just format` runs them all. The workflows pass actionlint and zizmor. The links resolve.
Actions are pinned to a full commit SHA, the version in a comment, as Dependabot keeps them.

A finding is fixed, or ignored on its line with the reason: `# shellcheck disable=SC2016  # why`.

## 5. Comments: only what is essential

A comment says what the code cannot: why it is so, the source it follows, the constraint it keeps.
Make it concise and precise, and never restate the code. A change that falsifies a comment rewrites
it. `compressman` and `bin2chd` print their header as their help: it is the manual.

## 6. Commits

[Conventional Commits](https://www.conventionalcommits.org/) are enforced by `cog check` locally and
in CI. The changelog is generated from them (`cliff.toml`), each entry showing its scope, so the
subject line is what a user reads. A tool's commit takes its name as scope; `!` or a `BREAKING CHANGE`
footer lists a commit first:

```text
fix(persist): show the help without root
feat(timer): take a clock time
feat(rsync-backup)!: require --target
```

The git hooks (`just install-hooks`) check the same before a commit and a push; never bypass them with
`--no-verify`. `git revert` writes `Revert "..."`, which they refuse: reword it as `revert: ...`.

## 7. Before you claim a change is done

Run `just checks`, and `just vm-test` for a change to `flash`, `persist` or `rsync-backup`. Say which you
ran: a pass is claimed only for what ran. If a check fails for reasons unrelated to your change, say so
rather than working around it.
