{ config, pkgs, lib, ... }:

{
  containers.qm = {
    autoStart = true;
    # Keep networking shared for the first QEMU smoke test; the container
    # still has its own PID, mount, user and systemd namespaces.
    privateNetwork = false;

    # The host owns the lifecycle and limits the lower-criticality workload.
    allowedDevices = [
      { node = "char-drm"; modifier = "rw"; }
      { node = "char-input"; modifier = "rw"; }
    ];

    extraFlags = [
      "--property=MemoryMax=512M"
      "--property=TasksMax=512"
      "--property=CPUQuota=100%"
    ];

    bindMounts = {
      "/dev/input" = {
        hostPath = "/dev/input";
        isReadOnly = false;
      };
      "/dev/dri" = {
        hostPath = "/dev/dri";
        isReadOnly = false;
      };
      "/run/udev" = {
        hostPath = "/run/udev";
        isReadOnly = true;
      };
    };

    config = { ... }:
      {
        system.stateVersion = "24.11";
        networking.hostName = "qm";
        networking.useHostResolvConf = lib.mkForce false;
        networking.nameservers = [ "1.1.1.1" ];
        networking.firewall.enable = true;

        services.getty.autologinUser = "root";
        users.users.root.initialPassword = "qm";
        users.groups.video = {};
        users.groups.render = {};

        systemd.oomd.enable = true;
        environment.systemPackages = with pkgs; [
          systemd
          procps
          iproute2
        ];
      };
  };
}
