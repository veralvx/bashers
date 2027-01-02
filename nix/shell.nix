# `nix develop`: what the checks and the workflows run. Not the tools' own dependencies, ffmpeg
# and Dolphin among them: the suites run through Nix (`just test`).
{ pkgs }:
pkgs.mkShell {
  packages = [
    pkgs.just
    pkgs.gh
    pkgs.jq
    pkgs.shellcheck
    pkgs.shfmt
    pkgs.ruff
    pkgs.ty
    pkgs.python3
    pkgs.actionlint
    pkgs.zizmor
    pkgs.lychee
    pkgs.dprint
    pkgs.cocogitto
    pkgs.git-cliff
    pkgs.nixfmt
    pkgs.nixf-diagnose
    pkgs.deadnix
  ];
}
