{
  description = "bashers: command-line tools in Bash";

  # the unstable channel: the tools' dependencies and the checks' tools move with each
  # `nix flake update` (Dependabot's, monthly), then `just checks`
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      # Linux alone: the tools use util-linux, systemd, /proc
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      # the two unfree dependencies, by name: unrar (compressman, unrar-files) and the RAR codec
      # of 7-Zip (unzip-files)
      pkgsFor = lib.genAttrs systems (
        system:
        import nixpkgs {
          inherit system;
          config.allowUnfreePredicate =
            pkg:
            lib.elem (lib.getName pkg) [
              "unrar"
              "p7zip"
            ];
        }
      );
      forAllSystems = f: lib.mapAttrs (_: f) pkgsFor;
    in
    {
      # `nix run github:veralvx/bashers#timer -- 5m`
      packages = forAllSystems (pkgs: import ./nix/packages.nix { inherit pkgs; });

      # the tools on the consumer's own nixpkgs, its overlays and its `allowUnfree`, as
      # `pkgs.bashers.<name>`: `timer` and `flash` are too general for top-level names
      overlays.default = final: _: { bashers = import ./nix/packages.nix { pkgs = final; }; };

      checks = forAllSystems (
        pkgs:
        import ./nix/checks.nix {
          inherit pkgs;
          tools = self.packages.${pkgs.stdenv.hostPlatform.system};
        }
      );

      # flash and persist on real disks, in a virtual machine: it wants KVM, so it is not in
      # `checks` (docs/testing.md)
      vmTests.x86_64-linux = import ./nix/vm-tests.nix {
        pkgs = pkgsFor.x86_64-linux;
        tools = self.packages.x86_64-linux;
      };

      # which lines of each tool its tests run (`just coverage`)
      coverage = forAllSystems (
        pkgs:
        import ./nix/coverage.nix {
          inherit pkgs;
          tools = self.packages.${pkgs.stdenv.hostPlatform.system};
        }
      );

      devShells = forAllSystems (pkgs: {
        default = import ./nix/shell.nix { inherit pkgs; };
      });

      # `nix fmt`: nixfmt, shfmt and just's own, through treefmt (nix/formatter.nix);
      # `nix fmt -- --ci` (`just nix`) formats, and fails if that changed a file
      formatter = forAllSystems (pkgs: import ./nix/formatter.nix { inherit pkgs; });
    };
}
