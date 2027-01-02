# The flake's checks: every suite (suites.nix), every command started with an empty environment,
# the format (`nix fmt`'s verdict), the shell (`just shell-check`), the Python (`just
# python-check`), the Nix (`just nix-check`), the workflows (actionlint, zizmor) and the local links
# (lychee).
{ pkgs, tools }:
let
  inherit (pkgs) lib;

  # what the suites read, so an edit elsewhere rebuilds none of them
  source = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../tests
      ../tools
    ];
  };

  suite =
    name:
    {
      path,
      env ? { },
      ...
    }:
    pkgs.runCommand "test-${name}" (env // { nativeBuildInputs = path; }) ''
      cp -r ${source} "$TMPDIR/repository"
      chmod -R u+w "$TMPDIR/repository"
      cd "$TMPDIR/repository"
      # the sandbox has no /usr/bin/env, which the scripts' shebangs name. --build: the flag names
      # the variable the search path is read from, and with neither flag it is empty, no
      # interpreter is found, and nothing is said.
      patchShebangs --build tools tests
      export HOME="$TMPDIR"
      bash tests/${name}/run.sh
      touch $out
    '';

  # a check on a writable copy, in a repository of its own: the recipes list git's files. Their
  # bash is named by its path, as the sandbox has no /usr/bin/env.
  onCopy =
    name: nativeBuildInputs: script:
    pkgs.runCommand name { inherit nativeBuildInputs; } ''
      cp -r ${../.} "$TMPDIR/repository"
      chmod -R u+w "$TMPDIR/repository"
      cd "$TMPDIR/repository"
      export HOME="$TMPDIR"
      substituteInPlace justfile \
        --replace-fail '#!/usr/bin/env bash' '#!${pkgs.bash}/bin/bash'
      git init --quiet
      git add --all
      ${script}
      touch $out
    '';
  shellTools = [
    pkgs.just
    pkgs.jq
    pkgs.gitMinimal
    pkgs.shellcheck
    pkgs.shfmt
  ];
in
lib.mapAttrs suite (import ./suites.nix { inherit pkgs tools; })
// {
  # every command as a user starts it, its wrapper alone giving it its environment
  starts = pkgs.runCommand "starts" { } ''
    failed=0
    for exe in ${lib.escapeShellArgs (map lib.getExe (lib.attrValues tools))}; do
      name=$(basename "$exe")
      got=0
      env -i HOME="$TMPDIR" "$exe" --help > log 2>&1 || got=$?
      if [ "$got" = 0 ] && grep -q "$name" log; then
        echo "PASS $name"
      else
        echo "FAIL $name (exit $got)"
        cat log
        failed=1
      fi
    done
    # --help comes before it looks for its programs; this has to reach typst
    echo '#let' > bad.typ
    if env -i ${lib.getExe tools.typreview} bad.typ > log 2>&1 || ! grep 'compilation failed' log; then
      echo "FAIL typreview, on a document"
      cat log
      failed=1
    fi
    [ "$failed" = 0 ]
    touch $out
  '';

  # the formatter's verdict on the whole tree: what `nix fmt` would change fails it
  format = (import ./formatter.nix { inherit pkgs; }).check ../.;

  shell = onCopy "shell" shellTools "just shell-check";
  python = onCopy "python" (
    shellTools
    ++ [
      pkgs.ruff
      pkgs.ty
      pkgs.python3
    ]
  ) "just python-check";
  nix = onCopy "nix" (
    shellTools
    ++ [
      pkgs.nixf-diagnose
      pkgs.deadnix
    ]
  ) "just nix-check";
  workflows = onCopy "workflows" (
    shellTools
    ++ [
      pkgs.actionlint
      pkgs.zizmor
    ]
  ) "just actionlint zizmor";
  # cacert: lychee builds its HTTP client, which loads a CA bundle, offline too
  links = onCopy "links" (
    shellTools
    ++ [
      pkgs.lychee
      pkgs.cacert
    ]
  ) "just links --offline";
}
