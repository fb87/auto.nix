{ config, pkgs, lib, modulesPath, ... }:

{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    (modulesPath + "/virtualisation/qemu-vm.nix")
    ../../modules/auto-nix
    ./domains.nix
    ./self-deploy.nix
  ];

  system.stateVersion = "26.11";

  # Stateless root: qemu-vm.nix mounts a tmpfs as / when there is no disk
  # image, so nothing survives a reboot and no root-qemu.qcow2 is created.
  virtualisation.diskImage = null;
  # QEMU boots the kernel directly; there is no bootloader to install, and
  # GRUB would fail on the tmpfs root during `switch-to-configuration switch`.
  boot.loader.grub.enable = false;
  # Room for the domains' memory limits (graphic alone may use 1G) and for
  # evaluating and building the configuration in the VM (self-deploy).
  virtualisation.memorySize = 4096;
  # Two CPUs: CPU 1 is reserved for the audio domain (./domains.nix).
  virtualisation.cores = 2;

  boot.initrd.kernelModules = [ "virtio_gpu" ];
  boot.kernelModules = [ "virtio_gpu" ];

  virtualisation.graphics = true;
  # Networking: the root has none; the network domain owns eth0
  # (autoNix.network in ./domains.nix).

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

  # The root has no network, so no remote logins: SSH goes to dao in the
  # graphic domain (forwarded by the network domain). No console autologin
  # and no passwords either.
  users.mutableUsers = false;
  users.allowNoPasswordLogin = true;

  environment.systemPackages = with pkgs; [
    util-linux
    acl
    procps
    iproute2
  ];

  documentation.enable = false;
  security.sudo.enable = false;

  # Keep the root partition deliberately free of a desktop stack.
  services.xserver.enable = false;

}
