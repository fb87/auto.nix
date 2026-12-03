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
  boot.kernelParams = [ "console=ttyS0" ];
  boot.initrd.kernelModules = [ "virtio_gpu" ];
  boot.kernelModules = [ "virtio_gpu" ];

  virtualisation.graphics = true;
  virtualisation.qemu.options = [
    "-vga none"
    "-device virtio-gpu-pci"
    "-display gtk"
  ];

  networking.hostName = "root-qemu";
  networking.useDHCP = true;
  networking.firewall.enable = true;
  networking.firewall.allowedTCPPorts = [ 22 ];

  services.openssh.enable = true;
  services.getty.autologinUser = "root";

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJNGfya7ay6x1FpliIVPU++OLyXt7ImdFkmRUIjLJ4Ke qemu-root"
  ];
  users.users.root.initialPassword = "root";
  environment.systemPackages = with pkgs; [
    util-linux
    procps
    iproute2
  ];

  documentation.enable = false;
  security.sudo.enable = false;

  # Keep the root partition deliberately free of a desktop stack. Graphics are
  # configured in the QM partition and only the explicitly shared GPU node is
  # made available there by modules/qm-graphics.nix.
  services.xserver.enable = false;


}
