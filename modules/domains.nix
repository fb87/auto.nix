{ config, lib, ... }:

let
  mkDomain = {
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
      ] ++ extraFlags;
      inherit config;
    };
in
{
  containers.graphic = mkDomain {
    memory = "1G";
    tasks = 512;
    privateNetwork = true;
    hostAddress = "192.168.100.1";
    localAddress = "192.168.100.2";
    allowedDevices = [
      { node = "char-drm"; modifier = "rw"; }
      { node = "char-input"; modifier = "rw"; }
    ];
    bindMounts = {
      "/run/domain-pipewire" = { hostPath = "/run/domain-pipewire"; isReadOnly = false; };
      "/dev/dri" = { hostPath = "/dev/dri"; isReadOnly = false; };
      "/dev/input" = { hostPath = "/dev/input"; isReadOnly = false; };
      "/run/udev" = { hostPath = "/run/udev"; isReadOnly = true; };
    };
    config = import ./domain-graphic.nix;
  };

  containers.audio = mkDomain {
    memory = "256M";
    tasks = 256;
    allowedDevices = [ { node = "char-alsa"; modifier = "rw"; } ];
    bindMounts = {
      "/run/domain-pipewire" = { hostPath = "/run/domain-pipewire"; isReadOnly = false; };
      "/dev/snd" = { hostPath = "/dev/snd"; isReadOnly = false; };
    };
    config = import ./domain-audio.nix;
  };

  containers.network = mkDomain {
    memory = "256M";
    tasks = 256;
    privateNetwork = false;
    config = import ./domain-network.nix;
  };

  containers.peripheral = mkDomain {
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
