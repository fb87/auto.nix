{ config, pkgs, lib, ... }:

{
  system.stateVersion = "26.11";
  networking.hostName = "graphic";
  # Gateway and DNS (the network domain) come from autoNix.network.

  # SSH for dao, forwarded from the network domain's uplink (port 22). The
  # root itself has no network. Password logins are allowed (dao has no
  # password in the VM, so only the key below works there).
  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = true;
    settings.PermitRootLogin = "no";
  };

  services.seatd.enable = true;
  systemd.services.seatd.environment.SEATD_VTBOUND = "0";
  hardware.graphics.enable = true;

  # No passwords: root is locked, and the session runs as dao. The domain
  # is administered from the root VM (nixos-container / machinectl).
  users.mutableUsers = false;
  users.allowNoPasswordLogin = true;
  # audio-clients and domain-admins come from autoNix.audioSharing and
  # autoNix.domainEnter (hosts/qemu/domains.nix).
  users.users.dao = {
    isNormalUser = true;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJNGfya7ay6x1FpliIVPU++OLyXt7ImdFkmRUIjLJ4Ke qemu-root"
    ];
    extraGroups = [ "seat" "video" "render" "input" "audio-clients" "domain-admins" ];
  };

  environment.systemPackages = with pkgs; [
    weston firefox foot fuzzel dunst grim kanshi
    swaylock brightnessctl playerctl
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
