{ config, lib, ... }:

let
  ids = import ./shared-ids.nix;

  mkDomain = {
    name,
    memory,
    cpu ? "100%",
    tasks ? 256,
    privateNetwork ? true,
    hostAddress ? null,
    hostAddress6 ? null,
    localAddress ? null,
    localAddress6 ? null,
    hostBridge ? null,
    extraVeths ? { },
    allowedDevices ? [ ],
    bindMounts ? { },
    extraFlags ? [ ],
    config,
  }:
    {
      autoStart = true;
      inherit privateNetwork hostAddress hostAddress6 localAddress localAddress6 hostBridge extraVeths allowedDevices bindMounts;
      extraFlags = [
        "--property=MemoryMax=${memory}"
        "--property=TasksMax=${toString tasks}"
        "--property=CPUQuota=${cpu}"
        # Own user namespace with a fixed range (see shared-ids.nix). Passed
        # directly instead of via `privateUsers`, which would also idmap the
        # /nix/store bind mount; virtiofs (the VM's store) cannot be idmapped.
        # The store then appears as nobody:nogroup inside, which is fine for
        # a read-only store.
        "--private-users=${toString ids.userns.${name}}"
        "--private-users-ownership=auto"
      ] ++ extraFlags;
      inherit config;
    };
in
{
  containers.graphic = mkDomain {
    name = "graphic";
    memory = "1G";
    tasks = 512;
    privateNetwork = true;
    # Graphic segment: bridged to the network domain, no root address on it.
    hostBridge = "br-graphic";
    localAddress = "192.168.100.2/24";
    allowedDevices = [
      { node = "char-drm"; modifier = "rw"; }
      { node = "char-input"; modifier = "rw"; }
    ];
    bindMounts = {
      "/run/domain-pipewire" = { hostPath = "/run/domain-pipewire"; isReadOnly = false; };
      # domain-enter broker sockets (see hosts/qemu/configuration.nix).
      "/run/domain-enter" = { hostPath = "/run/domain-enter"; isReadOnly = true; };
      "/dev/dri" = { hostPath = "/dev/dri"; isReadOnly = false; };
      "/dev/input" = { hostPath = "/dev/input"; isReadOnly = false; };
      "/run/udev" = { hostPath = "/run/udev"; isReadOnly = true; };
    };
    config = import ./domain-graphic.nix;
  };

  containers.audio = mkDomain {
    name = "audio";
    memory = "256M";
    tasks = 256;
    allowedDevices = [ { node = "char-alsa"; modifier = "rw"; } ];
    bindMounts = {
      "/run/domain-pipewire" = { hostPath = "/run/domain-pipewire"; isReadOnly = false; };
      "/dev/snd" = { hostPath = "/dev/snd"; isReadOnly = false; };
      # WirePlumber's ALSA monitor enumerates cards through the udev database.
      "/run/udev" = { hostPath = "/run/udev"; isReadOnly = true; };
    };
    config = import ./domain-audio.nix;
  };

  containers.network = mkDomain {
    name = "network";
    memory = "256M";
    tasks = 256;
    privateNetwork = true;
    # Uplink to the root (root side is ve-network).
    hostAddress = "10.10.0.1";
    localAddress = "10.10.0.2";
    extraVeths.lan-graphic = {
      hostBridge = "br-graphic";
      localAddress = "192.168.100.1/24";
    };
    config = import ./domain-network.nix;
  };

  containers.peripheral = mkDomain {
    name = "peripheral";
    memory = "256M";
    tasks = 256;
    allowedDevices = [
      { node = "char-usb_device"; modifier = "rw"; }
    ];
    bindMounts = {
      "/dev/bus/usb" = { hostPath = "/dev/bus/usb"; isReadOnly = false; };
      "/run/udev" = { hostPath = "/run/udev"; isReadOnly = true; };
    };
    config = import ./domain-peripheral.nix;
  };
}
