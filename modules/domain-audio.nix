{ config, pkgs, lib, ... }:

let
  shared = "/run/domain-pipewire";
  pw = config.services.pipewire.package;

  # Upstream pipewire.conf with the protocol-native socket list filled in:
  # the default sockets stay private to this domain, and one extra
  # client socket lives in the directory shared with the graphic domain.
  # The privileged pipewire-0-manager socket is deliberately not shared.
  domainPipewireConf = pkgs.runCommand "domain-pipewire-conf" { } ''
    mkdir -p $out/share/pipewire
    substitute ${pw}/share/pipewire/pipewire.conf $out/share/pipewire/pipewire.conf \
      --replace-fail \
        '#sockets = [ { name = "pipewire-0" }, { name = "pipewire-0-manager" } ]' \
        'sockets = [ { name = "pipewire-0" }, { name = "pipewire-0-manager" }, { name = "${shared}/pipewire-0" } ]'
  '';
in
{
  system.stateVersion = "26.11";
  networking.hostName = "audio";
  networking.useHostResolvConf = lib.mkForce true;
  services.pulseaudio.enable = false;
  services.pipewire = {
    enable = true;
    systemWide = true;
    pulse.enable = true;
    alsa.enable = true;
    configPackages = [ domainPipewireConf ];
    extraConfig.pipewire-pulse."10-domain-socket" = {
      "pulse.properties"."server.address" = [ "unix:native" "unix:${shared}/pulse/native" ];
    };
  };
  security.rtkit.enable = true;

  # Socket activation for the shared sockets, in their own units so the
  # default and manager sockets keep upstream's ownership. PipeWire matches
  # the passed file descriptors by path against the sockets configured above.
  # Only pipewire owns them here; the root VM grants the graphic domain's
  # audio-clients group access with an inherited ACL on the shared directory.
  systemd.sockets.pipewire-domain = {
    description = "PipeWire socket shared with client domains";
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "${shared}/pipewire-0" ];
    socketConfig = {
      Service = "pipewire.service";
      SocketUser = "pipewire";
      SocketGroup = "pipewire";
      SocketMode = "0660";
    };
  };
  systemd.sockets.pipewire-pulse-domain = {
    description = "PipeWire PulseAudio socket shared with client domains";
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "${shared}/pulse/native" ];
    socketConfig = {
      Service = "pipewire-pulse.service";
      SocketUser = "pipewire";
      SocketGroup = "pipewire";
      SocketMode = "0660";
    };
  };

  environment.systemPackages = with pkgs; [ pipewire wireplumber alsa-utils ];
}
