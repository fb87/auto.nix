{ config, pkgs, lib, ... }:

let
  ids = import ./shared-ids.nix;
in
{
  system.stateVersion = "26.11";
  networking.hostName = "graphic";
  networking.nameservers = [ "10.0.2.3" ];
  networking.defaultGateway = { address = "192.168.100.1"; interface = "eth0"; };
  networking.useHostResolvConf = lib.mkForce true;

  services.seatd.enable = true;
  systemd.services.seatd.environment.SEATD_VTBOUND = "0";
  hardware.graphics.enable = true;

  # No passwords: root is locked, and the session runs as dao. The domain
  # is administered from the root VM (nixos-container / machinectl).
  users.mutableUsers = false;
  users.allowNoPasswordLogin = true;
  # Same gid as in the audio domain; grants access to the shared sockets.
  users.groups.audio-clients.gid = ids.audioClientsGid;
  users.users.dao = {
    isNormalUser = true;
    extraGroups = [ "seat" "video" "render" "input" "audio-clients" ];
  };

  environment.systemPackages = with pkgs; [
    weston firefox foot fuzzel dunst grim kanshi
    swaylock brightnessctl playerctl wireplumber pipewire pulseaudio
    mesa mesa-demos
  ];
  fonts.packages = with pkgs; [ dejavu_fonts liberation_ttf ];
  fonts.fontconfig.enable = true;

  # Weston runs unprivileged; seatd (root) hands it DRM and input fds.
  systemd.services.graphic-session = {
    description = "QM graphical session";
    wantedBy = [ "multi-user.target" ];
    after = [ "seatd.service" ];
    requires = [ "seatd.service" ];
    serviceConfig = {
      User = "dao";
      Group = "users";
      SupplementaryGroups = [ "seat" "video" "render" "input" "audio-clients" ];
      RuntimeDirectory = "weston";
      RuntimeDirectoryMode = "0700";
      ExecStart = "${pkgs.weston}/bin/weston --backend=drm-backend.so --renderer=pixman --socket=wayland-0 --shell=desktop-shell.so --continue-without-input";
      Restart = "on-failure";
      RestartSec = 1;
      NoNewPrivileges = true;
    };
    environment = {
      PIPEWIRE_REMOTE = "/run/domain-pipewire/pipewire-0";
      PULSE_SERVER = "unix:/run/domain-pipewire/pulse/native";
      XDG_RUNTIME_DIR = "/run/weston";
      WAYLAND_DISPLAY = "wayland-0";
      XDG_SESSION_TYPE = "wayland";
      LIBSEAT_BACKEND = "seatd";
    };
  };
}
