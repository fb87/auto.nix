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

  enterSocket = t: path: what: {
    description = "domain-enter ${what} broker for the ${t} domain";
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "${dir}/${path}" ];
    socketConfig = {
      Accept = true;
      MaxConnections = 4;
      SocketUser = "root";
      # Named host group for the mapped domain-admins gid: SocketGroup=
      # resolves names, and machined's vg-* names only exist while the
      # container runs.
      SocketGroup = hostGroup;
      SocketMode = "0660";
    };
  };

  enterService = t: what: exec: {
    description = "domain-enter ${what} in the ${t} domain";
    requires = [ "container@${t}.service" ];
    after = [ "container@${t}.service" ];
    serviceConfig = {
      StandardInput = "socket";
      StandardOutput = "socket";
      StandardError = "socket";
      ExecStart = exec;
    };
  };

  # Reads one command line from the socket, logs it with the connection's
  # instance name (which carries the caller's uid), and runs it as root in
  # the target; the rest of the connection is the command's stdin.
  #
  # Reply protocol (to the client, pkgs/domain-enter.nix):
  #   "o <len>\n" <len bytes>   chunk of the command's stdout
  #   "e <len>\n" <len bytes>   chunk of the command's stderr
  #   "x <status>\n"            exit status, last frame
  # One framer per stream reads up to 64 KiB at a time; a lock keeps frames
  # from the two framers from interleaving.
  enterRun = t: pkgs.writeShellScript "domain-enter-run-${t}" ''
    set -u
    PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.util-linux ]}
    IFS= read -r cmd || exit 2
    logger -t domain-enter "run in ${t} (connection $1): $cmd"

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    mkfifo -m 0600 "$tmp/out" "$tmp/err"
    # Owned by the target's (mapped) root, so commands there can also reopen
    # /dev/stdout and /dev/stderr by path; $tmp itself stays private.
    chown ${toString (hostId t 0)} "$tmp/out" "$tmp/err"
    : > "$tmp/lock"

    framer() { # $1: frame type; reads the stream on stdin
      exec 9< "$tmp/lock"
      while :; do
        dd bs=65536 count=1 status=none of="$tmp/chunk.$1"
        len=$(stat -c %s "$tmp/chunk.$1")
        [ "$len" -gt 0 ] || break
        flock 9
        printf '%s %d\n' "$1" "$len"
        cat "$tmp/chunk.$1"
        flock -u 9
      done
    }
    framer o < "$tmp/out" & out_pid=$!
    framer e < "$tmp/err" & err_pid=$!

    rc=0
    ${config.systemd.package}/bin/systemd-run -M ${t} --quiet --wait --pipe --collect \
      -- /run/current-system/sw/bin/sh -lc "$cmd" > "$tmp/out" 2> "$tmp/err" || rc=$?
    wait "$out_pid" "$err_pid"

    logger -t domain-enter "run in ${t} (connection $1): exit $rc"
    printf 'x %d\n' "$rc"
  '';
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
      (lib.nameValuePair "domain-enter-${t}" (enterSocket t t "shell"))
      (lib.nameValuePair "domain-enter-${t}-run" (enterSocket t "${t}.run" "command"))
    ]) cfg.targets);

    systemd.services = lib.listToAttrs (lib.concatMap (t: [
      (lib.nameValuePair "domain-enter-${t}@" (enterService t "shell session"
        "${pkgs.socat}/bin/socat STDIO EXEC:'${config.systemd.package}/bin/machinectl shell root@${t}',pty,setsid,ctty,stderr,sane"))
      (lib.nameValuePair "domain-enter-${t}-run@" (enterService t "command" "${enterRun t} %i"))
    ]) cfg.targets);

    autoNix.domains.${cfg.from} = {
      bindMounts.${dir} = { hostPath = dir; isReadOnly = true; };
      config = { pkgs, ... }: {
        users.groups.domain-admins.gid = cfg.gid;
        environment.systemPackages = [ (pkgs.callPackage ../../pkgs/domain-enter.nix { }) ];
      };
    };

    assertions = [{
      assertion = !(lib.elem cfg.from cfg.targets);
      message = "autoNix.domainEnter.targets must not contain the source domain.";
    }];
  };
}
