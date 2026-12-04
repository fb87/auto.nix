{ config, lib, ... }:

let
  ids = import ./shared-ids.nix;

  # Hardening shared by every domain, applied through the domain's .nspawn
  # settings file (/etc/systemd/nspawn/<name>.nspawn), which systemd-nspawn
  # reads for the machine of that name. The user namespace already confines
  # capabilities to the domain; this further limits what the kernel exposes.
  commonExec = {
    # setuid/file capabilities cannot raise privileges inside a domain.
    NoNewPrivileges = true;
    # On top of nspawn's default filter: no setting clocks, no vm86, no
    # ptrace/perf, no kernel modules, no obsolete syscalls, no raw port I/O,
    # no swap management.
    SystemCallFilter = "~@clock @cpu-emulation @debug @module @obsolete @raw-io @swap";
  };

  # Socket address families. Every domain needs AF_UNIX (systemd, journald,
  # D-Bus) and AF_NETLINK (udev monitor, rtnetlink); only domains with a
  # network path get IP.
  localOnly = [ "AF_UNIX" "AF_NETLINK" ];
  withIp = localOnly ++ [ "AF_INET" "AF_INET6" ];

  # Resources (part of the domain's criticality). Set on the container's
  # service unit: the NixOS container service runs nspawn with --keep-unit,
  # and nspawn ignores --property= in that case.
  #   cpus       CPUs the domain may run on (AllowedCPUs)
  #   cpuWeight  share of contended CPU time (default 100)
  #   memoryLow  memory protected from reclaim under pressure
  #   oomScore   OOM killer preference (lower = killed later)
  mkDomain = {
    name,
    memory,
    cpu ? "100%",
    tasks ? 256,
    cpus,
    cpuWeight ? 100,
    memoryLow ? "0",
    oomScore ? 0,
    # Restart the domain when its configuration changes on a switch.
    restartIfChanged ? true,
    addressFamilies,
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
      container = {
        autoStart = true;
        inherit privateNetwork hostAddress hostAddress6 localAddress localAddress6 hostBridge extraVeths allowedDevices bindMounts restartIfChanged;
        extraFlags = [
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
      nspawn.Exec = commonExec // {
        RestrictAddressFamilies = lib.concatStringsSep " " addressFamilies;
      };
      service = {
        serviceConfig = {
          MemoryMax = memory;
          MemoryLow = memoryLow;
          TasksMax = tasks;
          CPUQuota = cpu;
          CPUWeight = cpuWeight;
          AllowedCPUs = cpus;
          OOMScoreAdjust = oomScore;
          # Health: a crashed domain comes back (the unit already restarts
          # on failure); give up if it keeps crashing.
          RestartSec = "2s";
        };
        unitConfig = {
          StartLimitIntervalSec = 120;
          StartLimitBurst = 5;
        };
      };
    };

  domains = {
    graphic = mkDomain {
      name = "graphic";
      memory = "1G";
      tasks = 512;
      # Shares CPU 0 with network and peripheral. Not restarted by a switch:
      # restarting it drops the display, so apply its changes explicitly
      # (systemctl restart container@graphic).
      cpus = "0";
      restartIfChanged = false;
      addressFamilies = withIp;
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

    audio = mkDomain {
      name = "audio";
      memory = "256M";
      tasks = 256;
      # Most time-critical domain: a CPU of its own, the largest CPU share,
      # protected memory, and last in line for the OOM killer.
      cpus = "1";
      cpuWeight = 1000;
      memoryLow = "128M";
      oomScore = -500;
      addressFamilies = localOnly;
      allowedDevices = [ { node = "char-alsa"; modifier = "rw"; } ];
      bindMounts = {
        "/run/domain-pipewire" = { hostPath = "/run/domain-pipewire"; isReadOnly = false; };
        "/dev/snd" = { hostPath = "/dev/snd"; isReadOnly = false; };
        # WirePlumber's ALSA monitor enumerates cards through the udev database.
        "/run/udev" = { hostPath = "/run/udev"; isReadOnly = true; };
      };
      config = import ./domain-audio.nix;
    };

    network = mkDomain {
      name = "network";
      memory = "256M";
      tasks = 256;
      cpus = "0";
      cpuWeight = 200;
      oomScore = -200;
      addressFamilies = withIp;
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

    peripheral = mkDomain {
      name = "peripheral";
      memory = "256M";
      tasks = 256;
      cpus = "0";
      cpuWeight = 50;
      oomScore = 300;
      addressFamilies = localOnly;
      allowedDevices = [
        { node = "char-usb_device"; modifier = "rw"; }
      ];
      bindMounts = {
        "/dev/bus/usb" = { hostPath = "/dev/bus/usb"; isReadOnly = false; };
        "/run/udev" = { hostPath = "/run/udev"; isReadOnly = true; };
      };
      config = import ./domain-peripheral.nix;
    };
  };
in
{
  containers = lib.mapAttrs (_: d: d.container) domains;
  systemd.nspawn = lib.mapAttrs (_: d: { settings = d.nspawn; }) domains;
  systemd.services = lib.mapAttrs' (n: d: lib.nameValuePair "container@${n}" d.service) domains;
}
