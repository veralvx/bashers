# flash, persist and rsync-backup, as installed, on empty disks with a real udev:
#   nix build .#vmTests.x86_64-linux.disk-tools -L
# Without KVM it takes some minutes, and Nix refuses to build it until told
# `--option system-features "kvm nixos-test"`.
{ pkgs, tools }:
let
  # its suites, and the script, for the cases with a stub
  rsync-backup = pkgs.lib.fileset.toSource {
    root = ../.;
    fileset = pkgs.lib.fileset.unions [
      ../tests/lib.sh
      ../tests/rsync-backup
      ../tools/rsync-backup.sh
    ];
  };
in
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
        tools.rsync-backup
        pkgs.rsync # for the cases with a stub
        pkgs.dosfstools
        pkgs.exfatprogs
        pkgs.ntfs3g
      ];
    };
    testScript = ''
      machine.wait_for_unit("multi-user.target")
      machine.succeed("bash ${../tests/disk-tools/run.sh} >&2", timeout=1800)
      machine.succeed("bash ${rsync-backup}/tests/rsync-backup/disks.sh >&2", timeout=600)
      # which skips its real mounts in the builder
      machine.succeed("bash ${rsync-backup}/tests/rsync-backup/run.sh >&2", timeout=600)
    '';
  };
}
