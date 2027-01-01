# flash and persist, as installed, on empty disks with a real udev:
#   nix build .#vmTests.x86_64-linux.disk-tools -L
# Without KVM it takes some minutes, and Nix refuses to build it until told
# `--option system-features "kvm nixos-test"`.
{ pkgs, tools }:
{
  disk-tools = pkgs.testers.runNixOSTest {
    name = "bashers-disk-tools";
    nodes.machine = {
      # vdb and vdc, in MiB
      virtualisation.emptyDiskImages = [
        256
        256
      ];
      environment.systemPackages = [
        tools.flash
        tools.persist
        pkgs.lvm2 # dmsetup
        pkgs.btrfs-progs
        pkgs.libisoburn # xorriso
      ];
    };
    testScript = ''
      machine.wait_for_unit("multi-user.target")
      machine.succeed("bash ${../tests/disk-tools/run.sh} >&2", timeout=1800)
    '';
  };
}
