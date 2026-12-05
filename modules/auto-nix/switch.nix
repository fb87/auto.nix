# domain-switch: an admin group in one domain may switch the whole system.
#
#   autoNix.switch = {
#     enable = true;
#     from = "graphic";                  # domain the client runs in
#     gid = 2002;                        # domain-admins group inside `from`
#     flake = "/etc/nixos";              # flake the root builds
#     configuration = "qemu-aarch64-linux";
#     nixUsers.dao = 1000;               # domain users allowed to use nix
#   };
#
# Clients run `domain-switch <action> [<system path>]`:
#   switch | test | boot | dry-activate | build   of the configured flake,
#                                                  or of a prebuilt system
#   rollback                                       to the previous generation
# The root builds (`nix build`) and activates; activation runs in its own
# transient unit, as nixos-rebuild does, so restarting units (including this
# broker's) cannot interrupt it. Requests and results are logged
# (journalctl -t domain-switch on the root).
#
# Nix: every domain sees the root's nix-daemon socket (the NixOS container
# module binds it in). Only root and the users listed in `nixUsers` (mapped
# to named host users) may use the daemon; other domains are refused.
{ config, lib, pkgs, ... }:

let
  inherit (lib) mkOption types;
  cfg = config.autoNix.switch;
  hostId = config.autoNix.hostId;
  dir = "/run/domain-switch";
  hostGroup = "${cfg.from}-domain-admins";
  broker = import ./lib/broker.nix { inherit pkgs lib; };
  nix = "${config.nix.package}/bin/nix --extra-experimental-features 'nix-command flakes'";
  attr = "${cfg.flake}#nixosConfigurations.${cfg.configuration}.config.system.build.toplevel";
  hostUser = name: "${cfg.from}-${name}";

  server = broker.mkServer {
    name = "domain-switch";
    tag = "domain-switch";
    path = [ config.nix.package config.systemd.package ];
    run = ''
      set -- $req
      action=''${1-}
      target=''${2-}
      profile=/nix/var/nix/profiles/system
      case "$action" in
        switch|test|boot|dry-activate|build|rollback) ;;
        *) echo "domain-switch: unknown action: $action" >&2; exit 2 ;;
      esac
      [ $# -le 2 ] || { echo "domain-switch: too many arguments" >&2; exit 2; }

      if [ "$action" = rollback ]; then
        [ -z "$target" ] || { echo "domain-switch: rollback takes no argument" >&2; exit 2; }
        nix-env -p "$profile" --rollback >&2
        toplevel=$(readlink -f "$profile")
        action=switch
      elif [ -z "$target" ]; then
        echo "domain-switch: building ${attr}" >&2
        toplevel=$(${nix} build --no-link --print-out-paths '${attr}')
      else
        case "$target" in
          /nix/store/*-nixos-system-*) ;;
          *) echo "domain-switch: not a NixOS system path: $target" >&2; exit 2 ;;
        esac
        nix-store --check-validity "$target" \
          || { echo "domain-switch: not in the store: $target" >&2; exit 2; }
        [ -x "$target/bin/switch-to-configuration" ] \
          || { echo "domain-switch: no switch-to-configuration in $target" >&2; exit 2; }
        toplevel=$target
      fi
      echo "$toplevel"

      if [ "$action" != build ]; then
        case "$action" in
          switch|boot) nix-env -p "$profile" --set "$toplevel" >&2 ;;
        esac
        systemd-run --quiet --wait --pipe --collect --unit=domain-switch-activate \
          -- "$toplevel/bin/switch-to-configuration" "$action" >&2
      fi
    '';
  };

  units = broker.mkUnits {
    name = "domain-switch";
    description = "domain-switch: build and activate the system for ${cfg.from}'s admins";
    path = "${dir}/socket";
    group = hostGroup;
    inherit server;
  };
in
{
  options.autoNix.switch = {
    enable = lib.mkEnableOption "domain-switch (system switches by an admin group in a domain)";
    from = mkOption {
      type = types.str;
      default = "graphic";
      description = "Domain whose domain-admins may switch the system.";
    };
    gid = mkOption {
      type = types.ints.unsigned;
      default = 2002;
      description = "gid of the domain-admins group inside `from`.";
    };
    flake = mkOption {
      type = types.str;
      description = "Flake (path or reference) the root builds for `domain-switch` without a system path.";
    };
    configuration = mkOption {
      type = types.str;
      description = "Name under nixosConfigurations in `flake`.";
    };
    nixUsers = mkOption {
      type = types.attrsOf types.ints.unsigned;
      default = { };
      description = ''
        Users of `from` (name = uid inside the domain) allowed to use the
        root's nix-daemon, as trusted users (they may already switch the
        system). Other domains' users are refused by the daemon.
      '';
    };
  };

  config = lib.mkMerge [
    # Restrict the daemon even when domain-switch is off.
    (lib.mkIf (config.autoNix.domains != { }) {
      nix.settings.allowed-users = [ "root" ] ++ lib.optionals cfg.enable (map hostUser (lib.attrNames cfg.nixUsers));
    })

    (lib.mkIf cfg.enable {
      users.groups.${hostGroup}.gid = hostId cfg.from cfg.gid;
      users.users = lib.mapAttrs' (name: uid: lib.nameValuePair (hostUser name) {
        uid = hostId cfg.from uid;
        isSystemUser = true;
        group = hostGroup;
        description = "${name} in the ${cfg.from} domain (nix-daemon access)";
      }) cfg.nixUsers;
      nix.settings.trusted-users = map hostUser (lib.attrNames cfg.nixUsers);

      systemd.tmpfiles.rules = [ "d ${dir} 0750 root ${hostGroup} -" ];
      systemd.sockets.domain-switch = units.socket;
      systemd.services."domain-switch@" = units.service;

      autoNix.domains.${cfg.from} = {
        bindMounts.${dir} = { hostPath = dir; isReadOnly = true; };
        config = { pkgs, ... }: {
          users.groups.domain-admins.gid = cfg.gid;
          nix.settings.experimental-features = [ "nix-command" "flakes" ];
          environment.systemPackages = [
            (pkgs.writeShellApplication {
              name = "domain-switch";
              runtimeInputs = [ (pkgs.callPackage ../../pkgs/broker-call.nix { }) ];
              text = ''
                usage() {
                  echo "usage: domain-switch <switch|test|boot|dry-activate|build> [<system path>]" >&2
                  echo "       domain-switch rollback" >&2
                  exit 2
                }
                [ $# -ge 1 ] && [ $# -le 2 ] || usage
                case "$1" in switch|test|boot|dry-activate|build|rollback) ;; *) usage ;; esac
                exec broker-call ${dir}/socket "$*"
              '';
            })
          ];
        };
      };
    })
  ];
}
