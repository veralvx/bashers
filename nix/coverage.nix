# kcov over every suite (suites.nix): result/<suite>/, a report of the lines of each tool that ran,
# and result/summary.tsv. Not a check: a line count is no verdict on a shell script, and kcov
# counts lines, not branches. flash and persist run in a virtual machine only, so they are not here.
{ pkgs, tools }:
let
  inherit (pkgs) lib;
  suites = import ./suites.nix { inherit pkgs tools; };

  report =
    name:
    {
      path,
      env ? { },
      raw ? null,
    }:
    pkgs.runCommand "coverage-${name}" (env // { nativeBuildInputs = path ++ [ pkgs.kcov ]; }) ''
      cp -r ${../tests} tests
      cp -r ${../tools} tools
      chmod -R u+w tests tools
      patchShebangs --build tools tests
      export HOME="$TMPDIR"
      mkdir -p $out shims
      # each command run through kcov, which adds every run of one script to one report
      # (cloexec: it reads until nothing holds its pipe, and a background timer would, for hours)
      through() { # NAME EXECUTABLE
        printf '#!%s\nexec kcov --bash-parser=%s --bash-method=DEBUG --bash-tracefd-cloexec --include-path=%s %s %s "$@"\n' \
          "$BASH" "$BASH" "$(readlink -f "$2")" "$out" "$2" > "shims/$1"
        chmod +x "shims/$1"
      }
      ${
        if raw != null then
          ''
            through ${raw} "$PWD/tools/${raw}.sh"
            export ${lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] raw)}="$PWD/shims/${raw}"
          ''
        else
          lib.concatMapStrings (tool: ''
            through ${tool} ${lib.getExe tools.${tool}}
          '') (lib.filter (tool: lib.elem tools.${tool} path) (lib.attrNames tools))
      }
      PATH="$PWD/shims:$PATH" bash tests/${name}/run.sh || echo "coverage: a test failed under kcov"
    '';
in
pkgs.runCommand "coverage" { nativeBuildInputs = [ pkgs.jq ]; } (
  ''
    mkdir $out
  ''
  + lib.concatStrings (
    lib.mapAttrsToList (name: suite: ''
      ln -s ${report name suite} $out/${name}
    '') suites
  )
  + ''
    for report in $out/*/; do
      for json in "$report"*/coverage.json; do
        jq -r '.files[] | [.file, .covered_lines, .total_lines, .percent_covered] | @tsv' "$json"
      done
    done | sed 's|^[^\t]*/||' | sort -u > $out/summary.tsv
    # a tool of which no line ran was not measured
    if grep $'\t0\t' $out/summary.tsv; then exit 1; fi
  ''
)
