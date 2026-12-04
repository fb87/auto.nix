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
  boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
  networking.firewall.extraCommands = ''
    iptables -t nat -A POSTROUTING -s 192.168.100.0/24 -o eth0 -j MASQUERADE
    iptables -A FORWARD -i ve-graphic -o eth0 -j ACCEPT
    iptables -A FORWARD -i eth0 -o ve-graphic -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  '';
  networking.firewall.extraStopCommands = ''
    iptables -t nat -D POSTROUTING -s 192.168.100.0/24 -o eth0 -j MASQUERADE || true
    iptables -D FORWARD -i ve-graphic -o eth0 -j ACCEPT || true
    iptables -D FORWARD -i eth0 -o ve-graphic -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT || true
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
    "d /run/domain-pipewire 0770 root root -"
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
