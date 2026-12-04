{ config, pkgs, lib, modulesPath, ... }:

{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    (modulesPath + "/virtualisation/qemu-vm.nix")
  ];

  system.stateVersion = "26.11";

  fileSystems."/" = {
    device = "tmpfs";
    fsType = "tmpfs";
  };

  boot.loader.grub.device = "/dev/vda";
  boot.initrd.kernelModules = [ "virtio_gpu" ];
  boot.kernelModules = [ "virtio_gpu" ];

  virtualisation.graphics = true;
  networking.useDHCP = true;
  networking.dhcpcd.denyInterfaces = [ "br-graphic" "lan-graphic" ];

  # L2-only bridge joining the graphic and network domains. The root keeps
  # no IPv4 or IPv6 address on it, so it cannot reach the graphic domain.
  networking.bridges.br-graphic.interfaces = [ ];
  boot.kernel.sysctl = {
    "net.ipv6.conf.br-graphic.disable_ipv6" = 1;
    "net.ipv6.conf.lan-graphic.disable_ipv6" = 1;
    "net.ipv6.conf.vb-graphic.disable_ipv6" = 1;
  };

  # The root only provides upstream NAT for the network domain's uplink.
  networking.nat = {
    enable = true;
    internalInterfaces = [ "ve-network" ];
  };
  # Domains may not open connections to the root itself. nixos-fw is
  # flushed on every firewall start, so inserting here is idempotent.
  networking.firewall.extraCommands = ''
    ip46tables -w -I nixos-fw 1 -i ve-network -m conntrack --ctstate NEW -j nixos-fw-refuse
  '';

  virtualisation.qemu.options = [
    "-vga none"
    "-device virtio-gpu-pci"
    # Sound card for the audio domain. USB controllers come from qemu-vm.nix.
    # No explicit -display: QEMU picks GTK when available, and NixOS tests
    # run headless with the same options.
    "-audiodev none,id=snd0"
    "-device ich9-intel-hda"
    "-device hda-duplex,audiodev=snd0"
  ];

  networking.hostName = "root-qemu";
  networking.firewall.enable = true;
  networking.firewall.allowedTCPPorts = [ 22 ];

  services.openssh.enable = true;
  services.getty.autologinUser = "root";

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJNGfya7ay6x1FpliIVPU++OLyXt7ImdFkmRUIjLJ4Ke qemu-root"
  ];
  users.users.root.initialPassword = "root";
  systemd.tmpfiles.rules = [
    # Owned by the audio domain's pipewire user (fixed NixOS uid) and the
    # cross-domain audio-clients group; see modules/shared-ids.nix.
    "d /run/domain-pipewire 0750 ${toString config.ids.uids.pipewire} ${toString (import ../../modules/shared-ids.nix).audioClientsGid} -"
  ];

  environment.systemPackages = with pkgs; [
    util-linux
    procps
    iproute2
  ];

  documentation.enable = false;
  security.sudo.enable = false;

  # Keep the root partition deliberately free of a desktop stack.
  services.xserver.enable = false;

}
