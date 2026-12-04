{ config, pkgs, lib, ... }:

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
  };
  security.rtkit.enable = true;
  systemd.sockets.pipewire.listenStreams = [
    "/run/domain-pipewire/pipewire-0"
  ];
  systemd.sockets.pipewire-pulse.listenStreams = [
    "/run/domain-pipewire/pulse/native"
  ];
  environment.systemPackages = with pkgs; [ pipewire wireplumber alsa-utils ];
}
