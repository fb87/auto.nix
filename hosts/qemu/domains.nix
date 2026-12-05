# The QEMU prototype's domains, built on modules/auto-nix.
{ config, pkgs, ... }:

let
  # Socket address families. Every domain needs AF_UNIX (systemd, journald,
  # D-Bus) and AF_NETLINK (udev monitor, rtnetlink); only domains with a
  # network path get IP.
  localOnly = [ "AF_UNIX" "AF_NETLINK" ];
  withIp = localOnly ++ [ "AF_INET" "AF_INET6" ];
in
{
  autoNix.domains = {
    graphic = {
      uidBase = 524288; # 0x80000
      memory = "1G";
      tasks = 512;
      # Shares CPU 0 with network and peripheral. Not restarted by a switch:
      # restarting it drops the display, so apply its changes explicitly
      # (systemctl restart container@graphic).
      cpus = "0";
      restartIfChanged = false;
      addressFamilies = withIp;
      allowedDevices = [
        { node = "char-drm"; modifier = "rw"; }
        { node = "char-input"; modifier = "rw"; }
      ];
      bindMounts = {
        "/dev/dri" = { hostPath = "/dev/dri"; isReadOnly = false; };
        "/dev/input" = { hostPath = "/dev/input"; isReadOnly = false; };
        "/run/udev" = { hostPath = "/run/udev"; isReadOnly = true; };
      };
      # seatd (root in the domain) opens DRM and input devices for Weston.
      deviceAcls = [
        { match = ''SUBSYSTEM=="drm", KERNEL=="card[0-9]*|renderD[0-9]*"''; users = [ 0 ]; }
        { match = ''SUBSYSTEM=="input", KERNEL=="event[0-9]*"''; users = [ 0 ]; }
      ];
      config = import ./domains/graphic.nix;
    };

    audio = {
      uidBase = 589824; # 0x90000
      memory = "256M";
      # Most time-critical domain: a CPU of its own, the largest CPU share,
      # protected memory, and last in line for the OOM killer.
      cpus = "1";
      cpuWeight = 1000;
      memoryLow = "128M";
      oomScore = -500;
      addressFamilies = localOnly;
      allowedDevices = [ { node = "char-alsa"; modifier = "rw"; } ];
      bindMounts = {
        "/dev/snd" = { hostPath = "/dev/snd"; isReadOnly = false; };
        # WirePlumber's ALSA monitor enumerates cards through the udev database.
        "/run/udev" = { hostPath = "/run/udev"; isReadOnly = true; };
      };
      # root and pipewire (uid 323) open the ALSA devices.
      deviceAcls = [ { match = ''SUBSYSTEM=="sound"''; users = [ 0 323 ]; } ];
      config = import ./domains/audio.nix;
    };

    network = {
      uidBase = 655360; # 0xA0000
      memory = "256M";
      cpus = "0";
      cpuWeight = 200;
      oomScore = -200;
      # AF_PACKET: DHCP on the uplink.
      addressFamilies = withIp ++ [ "AF_PACKET" ];
      config = import ./domains/network.nix;
    };

    peripheral = {
      uidBase = 720896; # 0xB0000
      memory = "256M";
      cpus = "0";
      cpuWeight = 50;
      oomScore = 300;
      addressFamilies = localOnly;
      allowedDevices = [ { node = "char-usb_device"; modifier = "rw"; } ];
      bindMounts = {
        "/dev/bus/usb" = { hostPath = "/dev/bus/usb"; isReadOnly = false; };
        "/run/udev" = { hostPath = "/run/udev"; isReadOnly = true; };
      };
      deviceAcls = [ { match = ''SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device"''; users = [ 0 ]; } ];
      config = import ./domains/peripheral.nix;
    };
  };

  # The network domain owns the uplink (QEMU's user network); the root has
  # no network. graphic sits on its own segment behind it, and SSH on the
  # uplink is forwarded to graphic (dao).
  autoNix.network = {
    enable = true;
    domain = "network";
    uplinks = [ "eth0" ];
    segments.graphic.prefix = "192.168.100";
    forwards = [ { port = 22; to = "graphic"; } ];
  };

  # graphic's audio-clients (gid 2001) may use the audio domain's PipeWire.
  autoNix.audioSharing = {
    enable = true;
    server = "audio";
    clients.graphic.gid = 2001;
  };

  # graphic's domain-admins (gid 2002) may switch the system: the root builds
  # the self-deploy flake (/etc/nixos), which dao edits in graphic at
  # /home/dao/nixos-config, or activates a prebuilt system (deploy).
  autoNix.switch = {
    enable = true;
    from = "graphic";
    gid = 2002;
    flake = "/etc/nixos";
    configuration = "qemu-${pkgs.stdenv.hostPlatform.system}";
    nixUsers.dao = 1000;
  };
  autoNix.selfDeploy.owner = config.autoNix.hostId "graphic" 1000;
  autoNix.domains.graphic.bindMounts."/home/dao/nixos-config" = {
    hostPath = "/var/lib/nixos-config/flake";
    isReadOnly = false;
  };
  systemd.services."container@graphic" = {
    wants = [ "nixos-config-seed.service" ];
    after = [ "nixos-config-seed.service" ];
  };

  # graphic's domain-admins (gid 2002) get root in the other domains.
  autoNix.domainEnter = {
    enable = true;
    from = "graphic";
    gid = 2002;
    targets = [ "audio" "network" "peripheral" ];
  };
}
