# The commands, each a writeShellApplication: its dependencies ahead of PATH, pinned by the
# consumer's nixpkgs, and ShellCheck run in its build. docs/packaging.md says why.
#
# `inheritPath = false` drops the caller's PATH, so an undeclared command is not found. The
# extractors, bin2chd, compressman and clean-caches keep it behind their inputs, and typreview does
# for Zathura, which opens a link with the user's xdg-open and browser.
#
# Nothing checks runtimeInputs: a missing entry fails only when the script runs, and only where
# the caller's PATH lacks it. Each entry names the binaries it brings, as a package's name is often
# not its command's (findmnt and flock are util-linux's); a tool that uses a coreutil declares
# coreutils.
{ pkgs }:
let
  inherit (pkgs) lib;

  tool =
    name:
    {
      description,
      script ? ../tools + "/${name}.sh",
      ...
    }@args:
    pkgs.writeShellApplication (
      {
        inherit name;
        text = builtins.readFile script;
        # for the suites that run the script itself (suites.nix)
        derivationArgs.passthru = { inherit (args) runtimeInputs; };
        meta = {
          inherit description;
          homepage = "https://github.com/veralvx/bashers";
          license = [
            lib.licenses.mit
            lib.licenses.asl20
          ];
          platforms = lib.platforms.linux;
          mainProgram = name;
        };
      }
      // removeAttrs args [
        "description"
        "script"
      ]
    );

  # the three extractors are one script, which dispatches on its name
  extractor = name: args: tool name (args // { script = ../tools/unzip-files.sh; });
in
lib.mapAttrs tool {
  bin2chd = {
    description = "Convert cue/bin discs to CHD, deleting a source only once its CHD replaces it";
    runtimeInputs = with pkgs; [
      mame-tools # chdman createcd / verify
      coreutils # basename dirname mktemp mv rm printf sort
      findutils # find -- its exit status gates the deletion
      gawk # --help
      gnugrep # chdman info's frame counts
      gnused # the cue parser
      util-linux # flock -- refuses a second instance in the same tree
    ];
  };

  cargo-hash = {
    description = "Print the src.hash of a crates.io crate without building it";
    runtimeInputs = with pkgs; [
      curl
      jq
      coreutils # sha256sum, mktemp, cut, base64
      gnused
      findutils
      gnutar # unpacks the .crate before hashing it
      gzip # tar xzf needs it
      nix # `nix hash path`: fetchCrate wants the NAR hash of the unpacked crate
    ];
    inheritPath = false;
  };

  clean-caches = {
    description = "Remove cache directories, found by their CACHEDIR.TAG";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gawk # --help
    ];
  };

  compresspdf = {
    description = "Compress a PDF, to a size cap if asked";
    runtimeInputs = with pkgs; [
      ghostscript
      qpdf # packs a PDF with no loss, and tells one from what is none
      util-linux # flock, for the workspaces of runs that were killed
      img2pdf # the script's first choice to reassemble pages, so its output is deterministic
      coreutils
      gawk
      gnugrep
    ];
    inheritPath = false;
  };

  compressman = {
    description = "Convert games to the compressed format their emulator reads, verified, and back";
    runtimeInputs = with pkgs; [
      mame-tools # chdman: createcd / createdvd / verify / info
      dolphin-emu # dolphin-tool: convert -f rvz, verify, header; nixpkgs has no build of it alone
      wiimms-iso-tools # wit: WBFS -> plain ISO for the SHA-1 cross-check
      _7zz # 7zz, the 7-Zip the script resolves first (7zz | 7z | 7za)
      zip # zip: the cartridge consoles (gb, gba, atari*) write .zip
      unzip # .zip (archives in; the cartridge consoles' output, in reverse)
      unrar # .rar
      gzip # .gz / .tgz
      xz # .xz / .txz
      gnutar # .tar and friends
      coreutils # stat df od tee numfmt sort head tail cut mktemp mv cp rm mkdir dd sha1sum id date
      util-linux # flock -- one instance per games directory
      findutils # find
      gnugrep # grep
      gnused # sed
      gawk # awk -- the chdman info parser
      # --validate --dat-path: `igir report` hashes inside zips, CHDs and RVZs, with the chdman on
      # PATH (`extractcd --splitbin`, for which mame-tools 0.264 was too old)
      igir # igir
    ];
  };

  flash = {
    description = "Write a disk image to a USB drive or SD card, and verify it";
    runtimeInputs = with pkgs; [
      coreutils
      util-linux # lsblk blockdev umount findmnt swapon wipefs flock
      diffutils # cmp -- the verification after the write
      gnugrep
      file
      systemd # udevadm
      pv # --throttle
    ];
    inheritPath = false;
  };

  persist = {
    description = "Add a persistence partition to a USB drive flashed with a Debian live image";
    runtimeInputs = with pkgs; [
      coreutils
      util-linux # sfdisk lsblk wipefs mount umount swapon swapoff findmnt mountpoint
      e2fsprogs # mkfs.ext4
      parted # partprobe
      systemd # udevadm
      gnugrep
    ];
    inheritPath = false;
  };

  rsync-backup = {
    description = "Mirror a set of paths into a backup directory";
    runtimeInputs = with pkgs; [
      rsync # the transfer and the deletion
      coreutils # mkdir basename readlink stat rm cat
      util-linux # flock, for the one-run-per-target lock
      findutils # find, only for --exclude-caches
    ];
    inheritPath = false;
  };

  sax = {
    description = "Extract the audio of presentations";
    # no errexit: the batch goes on past a failed presentation and counts it
    bashOptions = [
      "nounset"
      "pipefail"
    ];
    runtimeInputs = with pkgs; [
      # for its decoders, whatever audio a deck embeds; ffprobe too. nixpkgs' own build must do, as
      # the flake's packages get no other: no libfdk_aac, no CUDA
      ffmpeg-full
      _7zz # for the .pptx and the .odp, which are zip archives
      libgsf # gsf, for the .ppt; 7-Zip refuses many a sound one
      xmlstarlet # for the order of the slides
      coreutils
      findutils
    ];
    inheritPath = false;
  };

  timer = {
    description = "Countdown timer, in the foreground or the background";
    runtimeInputs = with pkgs; [
      coreutils # date sleep mkdir chmod rm cat mv id
      util-linux # setsid -- detaches the background child from the launcher
      libnotify # notify-send; without a notification daemon the script goes on silently
      pipewire # pw-play -- the --beep bell, on the same terms
    ];
    # unset, the script falls back to the terminal bell, then to silence
    runtimeEnv.TIMER_BELL = "${pkgs.sound-theme-freedesktop}/share/sounds/freedesktop/stereo/bell.oga";
    inheritPath = false;
  };

  typreview = {
    description = "Preview a Typst document in Zathura, recompiled as it changes";
    runtimeInputs = with pkgs; [
      typst
      zathura
      coreutils # cat mktemp realpath rm sleep
      util-linux # flock
    ];
  };
}
// lib.mapAttrs extractor {
  unzip-files = {
    description = "Extract every .7z, .zip and .gz here, each into its own directory";
    runtimeInputs = with pkgs; [
      _7zz # not p7zip, which lacks years of its fixes
      coreutils # basename chmod mkdir mktemp mv printf cat rm rmdir stat
    ];
  };

  unrar-files = {
    description = "Extract every .rar here, each into its own directory";
    runtimeInputs = with pkgs; [
      unrar # upstream's own: the free 7-Zip has no RAR decoder
      coreutils # basename chmod mkdir mktemp mv printf cat rm rmdir stat
    ];
  };

  untar-files = {
    description = "Extract every .tar here, compressed or not, each into its own directory";
    runtimeInputs = with pkgs; [
      gnutar
      gzip # .tar.gz: tar runs the compressor
      bzip2 # .tar.bz2
      xz # .tar.xz
      zstd # .tar.zst
      coreutils # basename chmod mkdir mktemp mv printf cat rm rmdir stat
    ];
  };
}
