{ config, pkgs, lib, ... }:

let
  ids = import ./shared-ids.nix;

  # Client for the root VM's domain-enter broker.
  #   domain-enter <target>                 interactive root shell
  #   domain-enter <target> -- <command>    run one command (via sh -lc);
  #                                         stdin, stdout and stderr pass
  #                                         through separately and the
  #                                         command's exit status is returned
  domain-enter = pkgs.writeShellApplication {
    name = "domain-enter";
    runtimeInputs = [ pkgs.socat pkgs.coreutils ];
    text = ''
      dir=/run/domain-enter
      usage() {
        echo "usage: domain-enter <target> [-- <command>]" >&2
        targets=""
        for s in "$dir"/*; do
          case "$s" in *.run) continue ;; esac
          [ -S "$s" ] && targets="$targets ''${s##*/}"
        done
        echo "targets:''${targets:- (none accessible)}" >&2
        exit 2
      }
      [ $# -ge 1 ] || usage
      target=$1; shift
      case "$target" in ""|*/*|.*|*.run) usage ;; esac

      if [ $# -eq 0 ]; then
        sock="$dir/$target"
        [ -S "$sock" ] || { echo "domain-enter: no such target or no access: $target" >&2; usage; }
        [ -t 0 ] || { echo "domain-enter: interactive mode needs a terminal; use: domain-enter $target -- <command>" >&2; exit 2; }
        exec socat "FILE:$(tty),raw,echo=0" "UNIX-CONNECT:$sock"
      fi

      [ "$1" = "--" ] || usage
      shift
      [ $# -ge 1 ] || usage
      cmd="$*"
      case "$cmd" in *$'\n'*) echo "domain-enter: command must be a single line" >&2; exit 2 ;; esac
      sock="$dir/$target.run"
      [ -S "$sock" ] || { echo "domain-enter: no such target or no access: $target" >&2; usage; }
      # First line is the command, the rest is its stdin. After stdin ends,
      # wait for the remote side to finish instead of socat's 0.5s default.
      # The reply is framed (see the broker in hosts/qemu/configuration.nix):
      # "o|e <len>" headers each followed by exactly <len> bytes for stdout
      # or stderr, then "x <status>". `read` takes one byte at a time from a
      # pipe and dd with bs=<len> never reads more than <len>, so nothing is
      # consumed past a frame.
      rc=0
      { printf '%s\n' "$cmd"; [ -t 0 ] || cat; } \
        | socat -t 86400 - "UNIX-CONNECT:$sock" \
        | (
            status=255
            while IFS=' ' read -r type len; do
              case "$len" in ""|*[!0-9]*) break ;; esac
              case "$type" in
                o) dd bs="$len" count=1 iflag=fullblock status=none ;;
                e) dd bs="$len" count=1 iflag=fullblock status=none >&2 ;;
                x) status=$((10#$len)); break ;;
                *) break ;;
              esac
            done
            if [ "$status" -eq 255 ] && [ "$type" != x ]; then
              echo "domain-enter: connection to $target failed or ended without an exit status" >&2
            fi
            exit "$status"
          ) || rc=$?
      exit "$rc"
    '';
  };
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
  # Same gid as on the root VM's domain-enter sockets (mapped).
  users.groups.domain-admins.gid = ids.domainAdminsGid;
  users.users.dao = {
    isNormalUser = true;
    extraGroups = [ "seat" "video" "render" "input" "audio-clients" "domain-admins" ];
  };

  environment.systemPackages = with pkgs; [
    weston firefox foot fuzzel dunst grim kanshi
    swaylock brightnessctl playerctl wireplumber pipewire pulseaudio
    mesa mesa-demos
    domain-enter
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
