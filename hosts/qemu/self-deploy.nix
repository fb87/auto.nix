# Self-deployment on the root VM: edit the flake inside the VM, then
#   nixos-rebuild switch --flake /etc/nixos#qemu-<system>
#
# The root filesystem is a tmpfs, so the editable flake lives on a separate
# persistent disk image (nixos-config.qcow2, next to where the VM is started,
# or $NIX_CONFIG_IMAGE). On first boot the disk is formatted and seeded with
# this flake's source; afterwards it is never overwritten. The flake's locked
# inputs are kept in the store so the configuration evaluates offline.
#
# A switched configuration still lasts only until reboot: QEMU boots the
# image's built system. Edits on the disk persist.
{ config, lib, pkgs, utils, ... }:

let
  cfg = config.autoNix.selfDeploy;
  hostPkgs = config.virtualisation.host.pkgs;
  mountPoint = "/var/lib/nixos-config";
  serial = "nixos-config";

  # Runs inside the VM start script (via the drive's file= value, which the
  # script expands): create the image on first use and print its path. $1 is
  # the directory the VM was started from.
  ensureImage = hostPkgs.writeShellScript "ensure-nixos-config-image" ''
    img=''${NIX_CONFIG_IMAGE:-$1/nixos-config.qcow2}
    if [ ! -e "$img" ]; then
      ${hostPkgs.qemu-utils}/bin/qemu-img create -f qcow2 "$img" 1G >&2
    fi
    ${hostPkgs.coreutils}/bin/realpath "$img"
  '';
in
{
  options.autoNix.selfDeploy = {
    source = lib.mkOption {
      type = lib.types.path;
      description = "Flake source seeded into /etc/nixos on first boot.";
    };
    inputs = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "Locked flake inputs kept in the store for offline evaluation.";
    };
    owner = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 0;
      description = "Host uid owning the seeded flake (e.g. a domain user's mapped uid, so it can edit it).";
    };
  };

  config = {
    virtualisation.qemu.drives = [{
      name = serial;
      # The start script has already done `cd "$TMPDIR"`, so $OLDPWD is the
      # directory the VM was started from.
      file = ''"$(${ensureImage} "$OLDPWD")"'';
      driveExtraOpts.werror = "report";
      deviceExtraOpts.serial = serial;
    }];

    virtualisation.fileSystems.${mountPoint} = {
      device = "/dev/disk/by-id/virtio-${serial}";
      fsType = "ext4";
      autoFormat = true;
      options = [ "nofail" "x-systemd.device-timeout=10s" ];
    };

    # A subdirectory keeps ext4's lost+found out of the flake, so an unedited
    # copy evaluates to exactly the running system.
    environment.etc."nixos".source = "${mountPoint}/flake";

    systemd.services.nixos-config-seed = {
      description = "Seed the editable flake in ${mountPoint}/flake";
      wantedBy = [ "multi-user.target" ];
      # Without the disk, seed onto the tmpfs (edits then last until reboot).
      wants = [ "${utils.escapeSystemdPath mountPoint}.mount" ];
      after = [ "${utils.escapeSystemdPath mountPoint}.mount" ];
      unitConfig.ConditionPathExists = "!${mountPoint}/flake/flake.nix";
      # Every edit changes the seeded source path and so this unit; there is
      # nothing to redo on a switch.
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        rm -rf ${mountPoint}/flake.tmp
        cp -r ${cfg.source} ${mountPoint}/flake.tmp
        chmod -R u+w ${mountPoint}/flake.tmp
        chown -R ${toString cfg.owner} ${mountPoint}/flake.tmp
        mv ${mountPoint}/flake.tmp ${mountPoint}/flake
        echo "seeded ${mountPoint}/flake from ${cfg.source}"
      '';
    };

    system.extraDependencies = [ cfg.source ] ++ cfg.inputs;
    nix.settings.experimental-features = [ "nix-command" "flakes" ];
    environment.systemPackages = [ pkgs.git ];
  };
}
