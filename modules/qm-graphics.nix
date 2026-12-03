{ config, pkgs, lib, ... }:

{
  containers.qm.config = { config, pkgs, ... }:
    {
      # Minimal graphical validation service. Weston uses DRM when a render
      # node is available and can be switched to headless/software rendering
      # in environments where QEMU does not expose virtio-gpu.
      environment.systemPackages = with pkgs; [
        weston
        mesa-demos
        mesa
      ];

      services.seatd.enable = true;
      systemd.services.seatd.environment.SEATD_VTBOUND = "0";

      users.users.qm = {
        isNormalUser = true;
        extraGroups = [ "seat" "video" "render" "input" ];
      };

      # Weston owns the virtual DRM device in this QEMU prototype. A real
      # deployment should use a dedicated non-root graphics user and seat
      # management; root here avoids logind/seat forwarding across nspawn.
      systemd.tmpfiles.rules = [
        "d /run/weston 0700 root root -"
      ];

      systemd.services.qm-graphics = {
        description = "QM graphical stack smoke test";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-udev-settle.service" ];
        serviceConfig = {
          User = "root";
          Group = "root";
          RuntimeDirectory = "weston";
          RuntimeDirectoryMode = "0700";
          WorkingDirectory = "/home/qm";
          ExecStart = "${pkgs.weston}/bin/weston --backend=drm-backend.so --renderer=pixman --socket=wayland-0 --shell=desktop-shell.so --continue-without-input";
          Restart = "on-failure";
          RestartSec = 1;
          NoNewPrivileges = true;
          PrivateNetwork = false;
        };
        environment = {
          XDG_RUNTIME_DIR = "/run/weston";
          WAYLAND_DISPLAY = "wayland-0";
          XDG_SESSION_TYPE = "wayland";
          LIBSEAT_BACKEND = "seatd";
        };
      };
    };
}
