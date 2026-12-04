# Audio sharing: one domain runs PipeWire on the sound hardware; client
# domains reach it only through sockets in a shared directory.
#
#   autoNix.audioSharing = {
#     enable = true;
#     server = "audio";
#     clients.graphic.gid = 2001;   # group inside the client domain
#   };
#
# The directory (/run/domain-pipewire) is owned by the server's pipewire user
# (mapped host uid). Each client's group (mapped host gid) may traverse it, and
# a default ACL gives it rw on the sockets the server creates there. Nobody in
# a client domain maps to the owner, so clients cannot replace the sockets.
# The privileged pipewire-0-manager socket stays private to the server.
{ config, lib, ... }:

let
  inherit (lib) mkOption types;
  cfg = config.autoNix.audioSharing;
  hostId = config.autoNix.hostId;
  dir = "/run/domain-pipewire";
  pipewireId = 323; # NixOS' fixed pipewire uid/gid
  serverOwner = toString (hostId cfg.server pipewireId);

  serverConfig = { config, pkgs, lib, ... }:
    let
      pw = config.services.pipewire.package;
      # Upstream pipewire.conf with the protocol-native socket list filled
      # in: the default sockets stay private to this domain, and one extra
      # client socket lives in the shared directory.
      domainPipewireConf = pkgs.runCommand "domain-pipewire-conf" { } ''
        mkdir -p $out/share/pipewire
        substitute ${pw}/share/pipewire/pipewire.conf $out/share/pipewire/pipewire.conf \
          --replace-fail \
            '#sockets = [ { name = "pipewire-0" }, { name = "pipewire-0-manager" } ]' \
            'sockets = [ { name = "pipewire-0" }, { name = "pipewire-0-manager" }, { name = "${dir}/pipewire-0" } ]'
      '';
      socket = what: service: path: {
        description = "${what} socket shared with client domains";
        wantedBy = [ "sockets.target" ];
        listenStreams = [ path ];
        socketConfig = {
          Service = service;
          SocketUser = "pipewire";
          SocketGroup = "pipewire";
          SocketMode = "0660";
        };
      };
    in
    {
      services.pulseaudio.enable = false;
      services.pipewire = {
        enable = true;
        systemWide = true;
        pulse.enable = true;
        alsa.enable = true;
        configPackages = [ domainPipewireConf ];
        extraConfig.pipewire-pulse."10-domain-socket" = {
          "pulse.properties"."server.address" = [ "unix:native" "unix:${dir}/pulse/native" ];
        };
      };
      security.rtkit.enable = true;
      # Socket activation for the shared sockets, in their own units so the
      # default and manager sockets keep upstream's ownership. PipeWire
      # matches the passed file descriptors by path against the sockets
      # configured above.
      systemd.sockets.pipewire-domain = socket "PipeWire" "pipewire.service" "${dir}/pipewire-0";
      systemd.sockets.pipewire-pulse-domain =
        socket "PipeWire PulseAudio" "pipewire-pulse.service" "${dir}/pulse/native";
      environment.systemPackages = with pkgs; [ pipewire wireplumber alsa-utils ];
    };

  clientConfig = gid: { pkgs, ... }: {
    users.groups.audio-clients.gid = gid;
    environment.variables = {
      PIPEWIRE_REMOTE = "${dir}/pipewire-0";
      PULSE_SERVER = "unix:${dir}/pulse/native";
    };
    environment.systemPackages = with pkgs; [ pipewire pulseaudio wireplumber ];
  };

  share = { hostPath = dir; isReadOnly = false; };
in
{
  options.autoNix.audioSharing = {
    enable = lib.mkEnableOption "PipeWire sharing from one domain to client domains";
    server = mkOption {
      type = types.str;
      default = "audio";
      description = "Domain that owns the sound hardware and runs PipeWire.";
    };
    clients = mkOption {
      type = types.attrsOf (types.submodule {
        options.gid = mkOption {
          type = types.ints.unsigned;
          description = "gid of the audio-clients group inside the client domain.";
        };
      });
      default = { };
      description = "Client domains and their audio-clients group.";
    };
    directory = mkOption {
      type = types.str;
      readOnly = true;
      default = dir;
      description = "Shared directory holding the PipeWire and Pulse sockets.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d ${dir} 0750 ${serverOwner} ${serverOwner} -"
      "d ${dir}/pulse 0750 ${serverOwner} ${serverOwner} -"
    ] ++ lib.concatLists (lib.mapAttrsToList (client: c:
      let g = toString (hostId client c.gid); in [
        "a+ ${dir} - - - - g:${g}:x,d:g:${g}:rw"
        "a+ ${dir}/pulse - - - - g:${g}:x,d:g:${g}:rw"
      ]) cfg.clients);

    autoNix.domains = {
      ${cfg.server} = {
        bindMounts.${dir} = share;
        config = serverConfig;
      };
    } // lib.mapAttrs (_: c: {
      bindMounts.${dir} = share;
      config = clientConfig c.gid;
    }) cfg.clients;
  };
}
