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
  # and what the script itself needs, for the cases that stub a program
  clean-caches = with' tools.clean-caches.runtimeInputs (installed [ "clean-caches" ]);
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
  # and what the script itself needs, for the cases that stub a program
  rsync-backup = with' tools.rsync-backup.runtimeInputs (installed [ "rsync-backup" ]);
  # and what the script itself needs, for the cases that stub a program
  sax = with' (tools.sax.runtimeInputs ++ [ pkgs.zip ]) (installed [ "sax" ]) // {
    # made by PowerPoint, with a sound; of the test data of Apache POI, and not copied here, as whose
    # the sound is, is not said
    env.POWERPOINT_FILE = pkgs.fetchurl {
      url = "https://svn.apache.org/repos/asf/poi/tags/REL_5_2_5/test-data/slideshow/sound.ppt";
      sha256 = "d6425bec34368c63317de62b8af0038f4b5592dcb236d8705019a8f2b7c2c0b1";
    };
  };
  # python3, procps (pgrep) and util-linux (script) are the suite's own; and what the script itself needs
  timer =
    with' (
      tools.timer.runtimeInputs
      ++ [
        pkgs.python3
        pkgs.procps
      ]
    ) (installed [ "timer" ])
    // {
      # sets the clock of one program
      env.FAKETIME_LIBRARY = "${pkgs.libfaketime}/lib/libfaketime.so.1";
      env.TZDIR = "${pkgs.tzdata}/share/zoneinfo";
      env.LOCALE_ARCHIVE = "${
        pkgs.glibcLocales.override {
          allLocales = false;
          locales = [
            "C.UTF-8/UTF-8"
            "en_US.UTF-8/UTF-8"
            "ps_AF/UTF-8"
          ];
        }
      }/lib/locale/locale-archive";
    };
  typreview = with' [ pkgs.procps ] (raw "typreview"); # pgrep pkill
}
