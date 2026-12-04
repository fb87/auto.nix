{ config, pkgs, lib, modulesPath, ... }:

let
  ids = import ../../modules/shared-ids.nix;
  inherit (ids) hostId;
  setfacl = "${pkgs.acl}/bin/setfacl";
  # Audio domain's pipewire user/group and graphic's audio-clients group,
  # as host IDs.
  audioPipewire = toString (hostId "audio" ids.pipewireId);
  graphicAudioClients = toString (hostId "graphic" ids.audioClientsGid);
in
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    (modulesPath + "/virtualisation/qemu-vm.nix")
  ];

  system.stateVersion = "26.11";

  # Stateless root: qemu-vm.nix mounts a tmpfs as / when there is no disk
  # image, so nothing survives a reboot and no root-qemu.qcow2 is created.
  virtualisation.diskImage = null;
  # Room for the domains' memory limits (graphic alone may use 1G).
  virtualisation.memorySize = 2048;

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

  # Root access is by SSH key only: no console autologin and no password.
  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = false;
    settings.KbdInteractiveAuthentication = false;
  };
  users.mutableUsers = false;
  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJNGfya7ay6x1FpliIVPU++OLyXt7ImdFkmRUIjLJ4Ke qemu-root"
  ];
  # Shared PipeWire directory: owned by the audio domain's pipewire user.
  # The graphic domain's audio-clients group may traverse it, and a default
  # ACL gives it rw on the sockets the audio domain creates there. Nobody
  # in graphic (root included) maps to the owner, so it cannot replace them.
  systemd.tmpfiles.rules = [
    "d /run/domain-pipewire 0750 ${audioPipewire} ${audioPipewire} -"
    "d /run/domain-pipewire/pulse 0750 ${audioPipewire} ${audioPipewire} -"
    "a+ /run/domain-pipewire - - - - g:${graphicAudioClients}:x,d:g:${graphicAudioClients}:rw"
    "a+ /run/domain-pipewire/pulse - - - - g:${graphicAudioClients}:x,d:g:${graphicAudioClients}:rw"
  ];

  # Device nodes are root-owned on the host and appear as nobody inside a
  # user namespace. Grant each owning domain's mapped users access; the
  # containers' cgroup device rules still apply on top.
  services.udev.extraRules = let
    grant = users: ''RUN+="${setfacl} -m ${lib.concatMapStringsSep "," (u: "u:${toString u}:rw") users} $env{DEVNAME}"'';
  in ''
    SUBSYSTEM=="drm", KERNEL=="card[0-9]*|renderD[0-9]*", ENV{DEVNAME}=="?*", ${grant [ (hostId "graphic" 0) ]}
    SUBSYSTEM=="input", KERNEL=="event[0-9]*", ENV{DEVNAME}=="?*", ${grant [ (hostId "graphic" 0) ]}
    SUBSYSTEM=="sound", ENV{DEVNAME}=="?*", ${grant [ (hostId "audio" 0) (hostId "audio" ids.pipewireId) ]}
    SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{DEVNAME}=="?*", ${grant [ (hostId "peripheral" 0) ]}
  '';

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
