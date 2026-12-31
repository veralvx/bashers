# The suites of tests/<name>/run.sh, and what each needs on PATH, for the flake's checks (checks.nix)
# and the coverage (coverage.nix). A `raw` suite runs the script of tools/ itself: it puts stubs in
# place of the programs the script calls, which a package's own, ahead of PATH, would hide. The
# others run the installed commands. What a suite calls that a tool also calls would not be missed
# if it left the tool's runtimeInputs; checks.nix's `starts` and the suites of installed commands
# with `inheritPath = false` find that.
{ pkgs, tools }:
let
  raw = tool: {
    raw = tool;
    path = tools.${tool}.runtimeInputs;
  };
  installed = names: { path = map (name: tools.${name}) names; };
  with' = extra: suite: suite // { path = suite.path ++ extra; };
in
{
  bin2chd = raw "bin2chd";
  cargo-hash = raw "cargo-hash";
  clean-caches = installed [ "clean-caches" ];
  # and what the script itself needs, for the cases that stub a program
  compresspdf =
    with' (tools.compresspdf.runtimeInputs ++ [ pkgs.poppler-utils ]) # pdftotext pdfinfo pdfimages
      (installed [ "compresspdf" ]);
  # python3 makes its images. Nothing else is added: what the script calls belongs to the package.
  compressman = with' [ pkgs.python3 ] (raw "compressman");
  extractors =
    with'
      (
        tools.unzip-files.runtimeInputs
        ++ [
          pkgs.python3
          pkgs.zip
        ]
      )
      (installed [
        "unzip-files"
        "unrar-files"
        "untar-files"
      ]);
  # and what the script itself needs, for the case that stubs rsync
  rsync-backup = with' tools.rsync-backup.runtimeInputs (installed [ "rsync-backup" ]);
  # and what the script itself needs, for the cases that stub a program
  sax = with' (tools.sax.runtimeInputs ++ [ pkgs.zip ]) (installed [ "sax" ]);
  timer = with' [ pkgs.util-linux ] (installed [ "timer" ]); # setsid, for the script itself
  typreview = with' [ pkgs.procps ] (raw "typreview"); # pgrep pkill
}
