# domain-enter: members of an admin group in one domain get root in others.
#
#   autoNix.domainEnter = {
#     enable = true;
#     from = "graphic";            # domain the client runs in
#     gid = 2002;                  # domain-admins group inside `from`
#     targets = [ "audio" ... ];   # never the root itself
#   };
#
# Domains cannot reach each other's namespaces, so a broker on the root does
# it. Per target, two sockets in /run/domain-enter, bind-mounted read-only
# into `from` only:
#   <target>      interactive root shell (`machinectl shell` on a pty)
#   <target>.run  one command: the first line received is run with `sh -lc`
#                 (login environment) via `systemd-run --pipe`
# Access is limited to `from`'s domain-admins group (mapped host gid).
# systemd names every connection's service after the caller's pid and uid,
# and run requests are logged, so the journal records who did what where.
{ config, lib, pkgs, ... }:

let
  inherit (lib) mkOption types;
  cfg = config.autoNix.domainEnter;
  hostId = config.autoNix.hostId;
  dir = "/run/domain-enter";
  hostGroup = "${cfg.from}-domain-admins";

  broker = import ./lib/broker.nix { inherit pkgs lib; };

  # One command in target `t`: the request line is run with `sh -lc` as
  # root in the target, as a child of the domain's own systemd (so the
  # domain's hardening applies), with the rest of the connection as stdin.
  runServer = t: broker.mkServer {
    name = "domain-enter-run-${t}";
    label = "run in ${t}";
    tag = "domain-enter";
    # Owned by the target's (mapped) root, so commands there can also reopen
    # /dev/stdout and /dev/stderr by path; $tmp itself stays private.
    prepare = ''chown ${toString (hostId t 0)} "$tmp/out" "$tmp/err"'';
    run = ''
      ${config.systemd.package}/bin/systemd-run -M ${t} --quiet --wait --pipe --collect \
        -- /run/current-system/sw/bin/sh -lc "$req"'';
  };

  # Interactive root shell in target `t` on a pty.
  shellServer = t: pkgs.writeShellScript "domain-enter-shell-${t}" ''
    exec ${pkgs.socat}/bin/socat STDIO EXEC:'${config.systemd.package}/bin/machinectl shell root@${t}',pty,setsid,ctty,stderr,sane
  '';

  units = t: {
    shell = broker.mkUnits {
      name = "domain-enter-${t}";
      description = "domain-enter shell session in the ${t} domain";
      path = "${dir}/${t}";
      group = hostGroup;
      server = shellServer t;
      requires = [ "container@${t}.service" ];
    };
    run = broker.mkUnits {
      name = "domain-enter-${t}-run";
      description = "domain-enter command in the ${t} domain";
      path = "${dir}/${t}.run";
      group = hostGroup;
      server = runServer t;
      requires = [ "container@${t}.service" ];
    };
  };
in
{
  options.autoNix.domainEnter = {
    enable = lib.mkEnableOption "domain-enter (root shells in other domains for an admin group)";
    from = mkOption {
      type = types.str;
      default = "graphic";
      description = "Domain whose domain-admins may enter the targets.";
    };
    gid = mkOption {
      type = types.ints.unsigned;
      default = 2002;
      description = "gid of the domain-admins group inside `from`.";
    };
    targets = mkOption {
      type = types.listOf types.str;
      description = "Domains that may be entered. The root is never a target.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${hostGroup}.gid = hostId cfg.from cfg.gid;
    systemd.tmpfiles.rules = [ "d ${dir} 0750 root ${hostGroup} -" ];

    systemd.sockets = lib.listToAttrs (lib.concatMap (t: [
      (lib.nameValuePair "domain-enter-${t}" (units t).shell.socket)
      (lib.nameValuePair "domain-enter-${t}-run" (units t).run.socket)
    ]) cfg.targets);

    systemd.services = lib.listToAttrs (lib.concatMap (t: [
      (lib.nameValuePair "domain-enter-${t}@" (units t).shell.service)
      (lib.nameValuePair "domain-enter-${t}-run@" (units t).run.service)
    ]) cfg.targets);

    autoNix.domains.${cfg.from} = {
      bindMounts.${dir} = { hostPath = dir; isReadOnly = true; };
      config = { pkgs, ... }: {
        users.groups.domain-admins.gid = cfg.gid;
        environment.systemPackages = [
          (pkgs.callPackage ../../pkgs/domain-enter.nix {
            broker-call = pkgs.callPackage ../../pkgs/broker-call.nix { };
          })
        ];
      };
    };

    assertions = [{
      assertion = !(lib.elem cfg.from cfg.targets);
      message = "autoNix.domainEnter.targets must not contain the source domain.";
    }];
  };
}
