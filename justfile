# This repository's automation: the commands are the workflows' (.github/workflows/). Formatted with
# `just --fmt --unstable`.

# The GitHub repository the changelog's compare links name: cliff.toml names none.
export repository := "veralvx/bashers"

[doc("List the recipes")]
default:
    @just --list --unsorted

# In Nix's sandbox, against the tools as built: nix/suites.nix says what each suite finds on PATH.
[doc("The suites named, or all: just test [timer sax ...] (tests/<name>/run.sh)")]
[positional-arguments]
test *suites:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ "$#" -eq 0 ]; then
        for suite in tests/*/run.sh; do
            name="$(basename "$(dirname "$suite")")"
            # just vm-test's
            if [ "$name" != disk-tools ]; then set -- "$@" "$name"; fi
        done
    fi
    system="$(nix eval --raw --impure --expr builtins.currentSystem)"
    nix build --no-update-lock-file --no-link --keep-going --print-build-logs \
        "${@/#/.#checks.$system.}"

[doc("flash, persist and rsync-backup on real disks, in a virtual machine: minutes with KVM (docs/testing.md)")]
vm-test:
    nix build --no-update-lock-file --no-link --print-build-logs .#vmTests.x86_64-linux.disk-tools

[doc("The lines of each tool its suite runs (kcov): a table, and a report of each in result/")]
coverage:
    #!/usr/bin/env bash
    set -euo pipefail
    system="$(nix eval --raw --impure --expr builtins.currentSystem)"
    nix build --no-update-lock-file ".#coverage.$system"
    column -t -s "$(printf '\t')" result/summary.tsv

# shellcheck and shfmt over every shell script git does not ignore -- shfmt finds them, by extension
# or shebang, and formats them as .editorconfig says -- and over this justfile's shell script
# recipes (a sh, bash, dash or ksh shebang), which no file holds: each taken from `just --dump`,
# the names the justfile exports declared before it for shellcheck (their values are just's
# expressions, not shell's), formatted in the justfile's own style (4 spaces). A script recipe
# takes its values as arguments, never as `{{ }}` spliced into its text, and names its shell in a
# shebang, not a `[script]` attribute (whose body holds none to read): both are refused here.
[doc("The shell: shellcheck and shfmt over the scripts, the git hooks and the justfile's script recipes")]
shell-check:
    #!/usr/bin/env bash
    set -euo pipefail
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
    failed=0
    just shfmt --diff || failed=1
    scripts=()
    while IFS= read -r file; do
        scripts+=("$file")
    done < <(just shfmt --find)
    if [ "${#scripts[@]}" -gt 0 ]; then
        shellcheck "${scripts[@]}" || failed=1
    fi
    dump="$(just --dump --dump-format json)"
    while IFS= read -r recipe; do
        if jq -e --arg recipe "$recipe" '.recipes[$recipe].attributes | any(type == "object" and has("script"))' <<< "$dump" > /dev/null; then
            echo "error: $recipe: a [script] recipe -- name its shell in a shebang instead" >&2
            failed=1
            continue
        fi
        # its shebang's program, or the one `env` runs, past env's options (`-S`)
        read -r -a shebang < <(jq -r --arg recipe "$recipe" '.recipes[$recipe].body[0][0] | ltrimstr("#!")' <<< "$dump")
        program="${shebang[0]-}"
        program="${program##*/}"
        if [ "$program" = env ]; then
            program=""
            for word in "${shebang[@]:1}"; do
                if [[ $word != -* ]]; then
                    program="$word"
                    break
                fi
            done
        fi
        case "$program" in
            sh | bash | dash | ksh) ;;
            *) continue ;;
        esac
        jq -r --arg recipe "$recipe" '
            .recipes[$recipe].body
            | map(map(if type == "string" then . else error("\($recipe): an interpolation in a script recipe: pass the value as an argument") end) | join(""))
            | join("\n")
        ' <<< "$dump" > "$work/$recipe" || {
            failed=1
            continue
        }
        # after the shebang, the variables just exports to it: the `export`ed assignments and
        # `$`-parameters, or every one under `set export`
        {
            head -n 1 "$work/$recipe"
            jq -r --arg recipe "$recipe" '
                .settings.export as $all
                | (.assignments[], .recipes[$recipe].parameters[])
                | select($all or .export)
                | "export \(.name)="
            ' <<< "$dump"
            tail -n +2 "$work/$recipe"
        } > "$work/$recipe.with-exports"
        (cd "$work" && shellcheck --shell="$program" "$recipe.with-exports") || failed=1
        (cd "$work" && shfmt --diff --indent 4 --case-indent --space-redirects --binary-next-line "$recipe") || failed=1
    done < <(jq -r '.recipes | to_entries[] | select(.value.shebang) | .key' <<< "$dump")
    exit "$failed"

# shfmt over every shell script git does not ignore and that exists (shfmt finds them, by extension
# or shebang): `just shfmt --find` lists them, `--diff` checks, `--write` formats.
[positional-arguments]
[private]
shfmt mode:
    #!/usr/bin/env bash
    set -euo pipefail
    # a process substitution's failure goes unseen (set -e): outside a repository, ls-files' would
    git rev-parse --is-inside-work-tree > /dev/null
    files=()
    while IFS= read -r -d '' file; do
        if [ -f "$file" ]; then files+=("$file"); fi
    done < <(git ls-files -z --cached --others --exclude-standard)
    # with no file, shfmt would read stdin; a command substitution, so a failing shfmt stops here
    found=""
    if [ "${#files[@]}" -gt 0 ]; then found="$(shfmt --find "${files[@]}")"; fi
    if [ -z "$found" ]; then exit 0; fi
    scripts=()
    while IFS= read -r file; do
        scripts+=("$file")
    done <<< "$found"
    case "$1" in
        --find) printf '%s\n' "${scripts[@]}" ;;
        *) shfmt "$1" "${scripts[@]}" ;;
    esac

# The justfile's own script recipes formatted as `just shell-check` holds them: each sh, bash, dash
# or ksh recipe taken from `just --dump`, through shfmt in the justfile's style, and put back in
# its place, 4 spaces in. A `[script]` recipe, or one with a `{{ }}` in it, is shell-check's to
# refuse, and is left as it is.
[private]
shfmt-recipes:
    #!/usr/bin/env bash
    set -euo pipefail
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
    dump="$(just --dump --dump-format json)"
    # the shebang's program, or the one `env` runs, past env's options (`-S`), as shell-check reads it
    names="$(jq -r '
        .recipes[]
        | select(.shebang)
        | select(.attributes | any(type == "object" and has("script")) | not)
        | select(all(.body[][]; type == "string"))
        | select(
            (.body[0][0] | ltrimstr("#!") | [splits("[ \t]+")] | map(select(. != ""))) as $words
            | ($words[0] | split("/") | last) as $program
            | if $program == "env" then [$words[1:][] | select(startswith("-") | not)][0] else $program end
            | IN("sh", "bash", "dash", "ksh")
        )
        | .name
    ' <<< "$dump")"
    if [ -z "$names" ]; then exit 0; fi
    while IFS= read -r recipe; do
        jq -r --arg recipe "$recipe" '.recipes[$recipe].body | map(join("")) | join("\n")' <<< "$dump" > "$work/body"
        shfmt --indent 4 --case-indent --space-redirects --binary-next-line "$work/body" > "$work/formatted"
        if cmp -s "$work/body" "$work/formatted"; then continue; fi
        # the recipe's line, then its body in place of the old: every line to the next at the
        # margin, less the blank lines before that one
        awk -v recipe="$recipe" -v formatted="$work/formatted" '
            function body(line) {
                while ((getline line < formatted) > 0) print (line == "" ? "" : "    " line)
                close(formatted)
            }
            state == 1 && $0 == "" { blanks++; next }
            state == 1 && /^[ \t]/ { blanks = 0; next }
            state == 1 {
                body()
                for (; blanks > 0; blanks--) print ""
                state = 2
            }
            state == 0 && $0 ~ ("^@?" recipe "([ \t][^:]*)?:") && $0 !~ ("^" recipe "[ \t]*:=") { state = 1 }
            { print }
            END { if (state == 1) body() }
        ' justfile > "$work/justfile"
        cat "$work/justfile" > justfile
    done <<< "$names"

# ruff's linter with every rule on (ruff.toml), its formatter, and ty: the Python that makes
# compressman's fixtures.
[doc("The Python: ruff check, ruff format, ty")]
python-check:
    ruff check
    ruff format --check
    ty check --error-on-warning

# nixf-diagnose and deadnix over every Nix file git does not ignore. -L leaves the unused names of
# an argument set to nixf-diagnose, which reports them too. Without --fail, deadnix succeeds
# whatever it finds.
[doc("The Nix: nixf-diagnose, deadnix")]
nix-check:
    #!/usr/bin/env bash
    set -euo pipefail
    # a process substitution's failure goes unseen (set -e): outside a repository, ls-files' would
    git rev-parse --is-inside-work-tree > /dev/null
    files=()
    while IFS= read -r -d '' file; do
        if [ -f "$file" ]; then files+=("$file"); fi
    done < <(git ls-files -z --cached --others --exclude-standard -- '*.nix')
    if [ "${#files[@]}" -eq 0 ]; then exit 0; fi
    failed=0
    nixf-diagnose -- "${files[@]}" || failed=1
    deadnix -L --fail -- "${files[@]}" || failed=1
    exit "$failed"

# actionlint runs shellcheck on each `run:` script too, when it is on PATH.
[doc("The workflows linted (actionlint)")]
actionlint:
    actionlint

# Offline -- an audit that would ask GitHub is skipped, so the verdict is the same on any
# connection -- and failing, not warning, on a file it cannot read.
[doc("The workflows' and Dependabot's security audited (zizmor)")]
zizmor:
    zizmor --offline --strict-collection --quiet .github

# lychee over the files git does not ignore, as lychee.toml says. Online, each link fetched
# (links.yml, monthly); `just links --offline` checks the local ones alone, `just checks`'s: the
# same verdict on any connection. A GITHUB_TOKEN in the environment spares GitHub's rate limit.
[doc("The links checked (lychee): just links [--offline]")]
[positional-arguments]
links *args:
    #!/usr/bin/env bash
    set -euo pipefail
    # a process substitution's failure goes unseen (set -e): outside a repository, ls-files' would
    git rev-parse --is-inside-work-tree > /dev/null
    files=()
    while IFS= read -r -d '' file; do
        if [ -f "$file" ]; then files+=("$file"); fi
    done < <(git ls-files -z --cached --others --exclude-standard)
    lychee --no-progress "$@" -- "${files[@]}"

# Every formatter a check holds the files to: the shell, the justfile, the Python, the Markdown and
# the TOML, then the Nix through `nix fmt` (which does all but the Markdown and the TOML again).
[doc("Format every file (modifies them)")]
format:
    just shfmt --write
    just shfmt-recipes
    just --fmt --unstable
    ruff format
    dprint fmt
    nix fmt --no-update-lock-file

[doc("Markdown and TOML formatted (dprint.json)")]
dprint-check:
    dprint check

# Dependabot has no dprint ecosystem: run it now and then.
[doc("The dprint plugins to their newest, and what they format anew")]
dprint-update:
    dprint config update
    dprint fmt

[doc("Every commit conventional (cog.toml)")]
cog:
    cog check

# `nix fmt -- --ci` formats -- treefmt has no check-only mode -- and fails if that changed a file:
# look at the change, then commit it. The flake's `format` check is the same verdict, on a copy.
# The lock is never rewritten: a stale one fails here, where Nix would otherwise rewrite it unseen.
[doc("The flake: its formatter's verdict, every system evaluated, this one's checks built (the suites too)")]
nix:
    nix fmt --no-update-lock-file -- --ci
    nix flake check --no-update-lock-file --no-build --all-systems
    nix flake check --no-update-lock-file

# `nix` last: the slowest. The flake sees git's files only: a new file is invisible to it until
# `git add`ed.
[doc("Every check but the virtual machine's, the flake's last")]
checks: shell-check python-check nix-check actionlint zizmor (links "--offline") dprint-check cog nix

# Opt-in, as every git hook is: a clone never installs one, so CI stays the gate.
# `git config --unset core.hooksPath` turns them off again.
[doc("Use .githooks: the shell, the Python, the Nix, the workflows and dprint before a commit; Conventional Commits for the message and before a push")]
install-hooks:
    git config core.hooksPath .githooks

[doc("The changelog (cliff.toml): `just changelog --unreleased` previews the next release")]
[positional-arguments]
changelog *args:
    git cliff --offline --github-repo "$repository" "$@"

# Every step here, in order. No file holds the version: a release is its tag, `v<version>`, and the
# changelog's section; the first is 0.1.0, whatever the level.
# The tag makes the GitHub release (release.yml). No tests here: what is released is origin's main,
# and CI has to have passed on it.
[doc("Release: just release <major|minor|patch> -- changelog, commit, tag, push")]
[positional-arguments]
release level:
    #!/usr/bin/env bash
    set -euo pipefail

    # 0. The level -- passed as $1, never spliced into this script's text
    case "$1" in
        major | minor | patch) level="$1" ;;
        *)
            echo "error: the level must be major, minor or patch (got '$1')" >&2
            exit 1
            ;;
    esac

    # 1. From a clean main that is origin's -- pushed, so the commit released is the one CI ran on
    if [ -n "$(git status --porcelain)" ]; then
        echo "error: the working tree is not clean: commit or stash first" >&2
        exit 1
    fi
    if [ "$(git branch --show-current)" != main ]; then
        echo "error: a release is cut from main" >&2
        exit 1
    fi
    git fetch origin
    if ! git rev-parse --quiet --verify origin/main > /dev/null; then
        echo "error: origin has no main: push it first" >&2
        exit 1
    fi
    if [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]; then
        echo "error: main is not origin/main: push (and let CI pass) or pull first" >&2
        exit 1
    fi

    # The newest run of each workflow. dprint's runs only where its files changed, a run can be
    # skipped, and a dead link is not the commit's.
    runs="$(gh run list --repo "$repository" --commit "$(git rev-parse HEAD)" --json workflowName,createdAt,conclusion)"
    if ! jq --exit-status 'map(select(.workflowName != "Links")) | group_by(.workflowName) | map(max_by(.createdAt))
        | any(.workflowName == "Nix" and .conclusion == "success")
            and all(.conclusion == "success" or .conclusion == "skipped")' <<< "$runs" > /dev/null; then
        echo "error: CI has not passed on this commit: $runs" >&2
        echo "Dependabot's merges start none: gh workflow run nix.yml --repo $repository --ref main" >&2
        exit 1
    fi

    # 2. The version: the latest release tag's, bumped by the level; 0.1.0 with no tag yet. Its
    # glob also takes a pre-release's (v1.2.3-rc.1), which no arithmetic reads: left out
    tags="$(git tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-version:refname)"
    latest="$(grep -m 1 -E '^v[0-9]+\.[0-9]+\.[0-9]+$' <<< "$tags" || true)"
    if [ -z "$latest" ]; then
        version=0.1.0
    else
        IFS=. read -r major minor patch <<< "${latest#v}"
        case "$level" in
            major) version="$((major + 1)).0.0" ;;
            minor) version="$major.$((minor + 1)).0" ;;
            patch) version="$major.$minor.$((patch + 1))" ;;
        esac
    fi
    tag="v$version"
    if git rev-parse --quiet --verify "refs/tags/$tag" > /dev/null; then
        echo "error: $tag is already tagged" >&2
        exit 1
    fi

    # 3. Something to release: a commit since the last tag that enters the changelog
    entries="$(just changelog --unreleased --context | jq '[.[].commits | length] | add // 0')"
    if [ "$entries" -eq 0 ]; then
        echo "error: nothing to release -- no commit since the last tag would enter the changelog" >&2
        exit 1
    fi

    # If anything below fails before the commit, put back what it changed: the tree was clean, so
    # HEAD's files are exactly that, and a changelog the first release created goes.
    restore() {
        echo "Release aborted -- restoring the files it changed." >&2
        git reset --quiet --hard HEAD
        if ! git cat-file -e HEAD:CHANGELOG.md 2> /dev/null; then
            rm -f CHANGELOG.md
        fi
    }
    trap restore ERR

    # 4. The changelog, the release's section on top
    just changelog --tag "$tag" --output CHANGELOG.md

    # 5. Commit, then change the trap: a refused commit (a git hook) still restores the files, but
    #    once committed, a failure is finished by hand -- a re-run would bump again
    git add CHANGELOG.md
    git commit -m "chore(release): $tag"
    finish() {
        echo "error: $tag is committed; finish it by hand: git tag -a $tag -m 'Release $tag' (unless tagged), then git push --atomic origin main $tag" >&2
    }
    trap finish ERR
    git tag -a "$tag" -m "Release $tag"

    # 6. The commit and the tag together, both or neither
    git push --atomic origin main "$tag"
    echo "Released $tag: release.yml takes it from here."
