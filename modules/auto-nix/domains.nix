# Isolated domains: one systemd-nspawn container per domain, each in its own
# user namespace, with its own resources, hardening and device grants.
#
#   autoNix.domains.<name> = {
#     uidBase = 524288;                 # container uid N = host uid base + N
#     memory = "1G"; cpus = "0"; ...    # resources (container@<name> unit)
#     addressFamilies = [ ... ];        # allowed socket families
#     allowedDevices / bindMounts       # device nodes and shared paths
#     deviceAcls = [ { match; users; } ]  # host udev ACLs for mapped users
#     network = { ... };                # passed to containers.<name>
#     config = { ... };                 # the domain's own NixOS config
#   };
{ config, lib, pkgs, ... }:

let
  inherit (lib) mkOption types;
  cfg = config.autoNix;

  domainModule = { name, ... }: {
    options = {
      uidBase = mkOption {
        type = types.ints.unsigned;
        description = ''
          Start of the domain's user namespace range: container uid/gid N is
          host uid/gid uidBase + N. Must be a multiple of 65536 and not
          overlap other domains. Root inside the domain is thereby an
          unprivileged host user; anything shared across domains must be
          granted to the mapped host IDs explicitly.
        '';
      };

      memory = mkOption { type = types.str; description = "MemoryMax of the domain."; };
      memoryLow = mkOption { type = types.str; default = "0"; description = "MemoryLow: memory protected from reclaim."; };
      tasks = mkOption { type = types.ints.positive; default = 256; description = "TasksMax of the domain."; };
      cpuQuota = mkOption { type = types.str; default = "100%"; description = "CPUQuota of the domain."; };
      cpus = mkOption { type = types.str; description = "AllowedCPUs of the domain."; };
      cpuWeight = mkOption { type = types.ints.positive; default = 100; description = "CPUWeight: share of contended CPU time."; };
      oomScore = mkOption { type = types.int; default = 0; description = "OOMScoreAdjust (lower = killed later)."; };
      restartIfChanged = mkOption {
        type = types.bool;
        default = true;
        description = "Restart the domain when its configuration changes on a switch.";
      };

      addressFamilies = mkOption {
        type = types.listOf types.str;
        description = "Socket address families the domain may use (AF_UNIX and AF_NETLINK are always needed).";
      };

      allowedDevices = mkOption {
        type = types.listOf (types.attrsOf types.str);
        default = [ ];
        description = "Device cgroup rules, as containers.<name>.allowedDevices.";
      };
      bindMounts = mkOption {
        type = types.attrsOf types.anything;
        default = { };
        description = "Bind mounts, as containers.<name>.bindMounts.";
      };
      deviceAcls = mkOption {
        type = types.listOf (types.submodule {
          options = {
            match = mkOption { type = types.str; description = "udev match keys, e.g. SUBSYSTEM==\"drm\"."; };
            users = mkOption { type = types.listOf types.ints.unsigned; description = "uids inside the domain granted rw."; };
          };
        });
        default = [ ];
        description = ''
          Device nodes are root-owned on the host and appear as nobody inside
          a user namespace. Each entry adds a host udev rule granting the
          given (mapped) domain users rw on matching nodes.
        '';
      };

      network = mkOption {
        type = types.attrsOf types.anything;
        default = { privateNetwork = true; };
        description = ''
          Network options passed to containers.<name> (privateNetwork,
          hostAddress, localAddress, hostBridge, extraVeths, interfaces, ...).
        '';
      };

      extraFlags = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Extra systemd-nspawn flags.";
      };

      config = mkOption {
        type = types.deferredModule;
        default = { };
        description = "The domain's NixOS configuration.";
      };
    };
  };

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

  setfacl = "${pkgs.acl}/bin/setfacl";
in
{
  options.autoNix = {
    domains = mkOption {
      type = types.attrsOf (types.submodule domainModule);
      default = { };
      description = "Isolated domains (systemd-nspawn containers).";
    };

    hostId = mkOption {
      type = types.functionTo (types.functionTo types.int);
      readOnly = true;
      default = domain: id: cfg.domains.${domain}.uidBase + id;
      description = "Host uid/gid of uid/gid `id` inside `domain`.";
    };
  };

  config = lib.mkIf (cfg.domains != { }) {
    containers = lib.mapAttrs (name: d: {
      autoStart = true;
      inherit (d) allowedDevices bindMounts restartIfChanged config;
      extraFlags = [
        # Own user namespace with a fixed range. Passed directly instead of
        # via `privateUsers`, which would also idmap the /nix/store bind
        # mount; virtiofs (the VM's store) cannot be idmapped. The store then
        # appears as nobody:nogroup inside, which is fine for a read-only store.
        "--private-users=${toString d.uidBase}"
        "--private-users-ownership=auto"
      ] ++ d.extraFlags;
    } // d.network) cfg.domains;

    systemd.nspawn = lib.mapAttrs (_: d: {
      settings.Exec = commonExec // {
        RestrictAddressFamilies = lib.concatStringsSep " " d.addressFamilies;
      };
    }) cfg.domains;

    # Resources are set on the container's service unit: the NixOS container
    # service runs nspawn with --keep-unit, and nspawn ignores --property=
    # in that case.
    systemd.services = lib.mapAttrs' (name: d: lib.nameValuePair "container@${name}" {
      serviceConfig = {
        MemoryMax = d.memory;
        MemoryLow = d.memoryLow;
        TasksMax = d.tasks;
        CPUQuota = d.cpuQuota;
        CPUWeight = d.cpuWeight;
        AllowedCPUs = d.cpus;
        OOMScoreAdjust = d.oomScore;
        # Health: a crashed domain comes back (the unit already restarts on
        # failure); give up if it keeps crashing.
        RestartSec = "2s";
      };
      unitConfig = {
        StartLimitIntervalSec = 120;
        StartLimitBurst = 5;
      };
    }) cfg.domains;

    services.udev.extraRules = lib.concatStrings (lib.mapAttrsToList (name: d:
      lib.concatMapStrings (acl: ''
        ${acl.match}, ENV{DEVNAME}=="?*", RUN+="${setfacl} -m ${
          lib.concatMapStringsSep "," (u: "u:${toString (d.uidBase + u)}:rw") acl.users
        } $env{DEVNAME}"
      '') d.deviceAcls
    ) cfg.domains);

    assertions = let
      bases = lib.mapAttrsToList (_: d: d.uidBase) cfg.domains;
    in [
      {
        assertion = lib.all (b: lib.mod b 65536 == 0 && b > 0) bases;
        message = "autoNix.domains.*.uidBase must be positive multiples of 65536.";
      }
      {
        assertion = lib.length (lib.unique bases) == lib.length bases;
        message = "autoNix.domains.*.uidBase must be distinct.";
      }
    ];
  };
}
