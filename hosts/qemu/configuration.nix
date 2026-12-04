{ config, pkgs, lib, modulesPath, ... }:

let
  ids = import ../../modules/shared-ids.nix;
  inherit (ids) hostId;
  setfacl = "${pkgs.acl}/bin/setfacl";
  # Audio domain's pipewire user/group and graphic's audio-clients group,
  # as host IDs.
  audioPipewire = toString (hostId "audio" ids.pipewireId);
  graphicAudioClients = toString (hostId "graphic" ids.audioClientsGid);

  # Domains that graphic's domain-admins may enter. The root VM itself is
  # deliberately not a target: it stays reachable by SSH key only.
  enterTargets = [ "audio" "network" "peripheral" ];

  enterSocket = t: path: what: {
    description = "domain-enter ${what} broker for the ${t} domain";
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "/run/domain-enter/${path}" ];
    socketConfig = {
      Accept = true;
      MaxConnections = 4;
      SocketUser = "root";
      # Named host group for graphic's mapped domain-admins gid: SocketGroup=
      # resolves names, and machined's vg-graphic-* names only exist while
      # the container runs.
      SocketGroup = "graphic-domain-admins";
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
  # Reply protocol (to the client in the graphic domain):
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
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    (modulesPath + "/virtualisation/qemu-vm.nix")
    ../../modules/self-deploy.nix
  ];

  system.stateVersion = "26.11";

  # Stateless root: qemu-vm.nix mounts a tmpfs as / when there is no disk
  # image, so nothing survives a reboot and no root-qemu.qcow2 is created.
  virtualisation.diskImage = null;
  # QEMU boots the kernel directly; there is no bootloader to install, and
  # GRUB would fail on the tmpfs root during `switch-to-configuration switch`.
  boot.loader.grub.enable = false;
  # Room for the domains' memory limits (graphic alone may use 1G) and for
  # evaluating and building the configuration in the VM (self-deploy).
  virtualisation.memorySize = 4096;
  # Two CPUs: CPU 1 is reserved for the audio domain (modules/domains.nix).
  virtualisation.cores = 2;

  boot.initrd.kernelModules = [ "virtio_gpu" ];
  boot.kernelModules = [ "virtio_gpu" ];

  virtualisation.graphics = true;
  networking.useDHCP = true;
  networking.dhcpcd.denyInterfaces = [ "br-graphic" "lan-graphic" ];

  # L2-only bridge joining the graphic and network domains. The root keeps
  # no IPv4 or IPv6 address on it, so it cannot reach the graphic domain.
  networking.bridges.br-graphic.interfaces = [ ];
  boot.kernel.sysctl = {
    "net.ipv6.conf.br-graphic.disable_ipv6" = 1;
    "net.ipv6.conf.lan-graphic.disable_ipv6" = 1;
    "net.ipv6.conf.vb-graphic.disable_ipv6" = 1;
  };

  # The root only provides upstream NAT for the network domain's uplink.
  networking.nat = {
    enable = true;
    internalInterfaces = [ "ve-network" ];
  };
  # Domains may not open connections to the root itself. nixos-fw is
  # flushed on every firewall start, so inserting here is idempotent.
  networking.firewall.extraCommands = ''
    ip46tables -w -I nixos-fw 1 -i ve-network -m conntrack --ctstate NEW -j nixos-fw-refuse
  '';

  virtualisation.qemu.options = [
    "-vga none"
    "-device virtio-gpu-pci"
    # Sound card for the audio domain. USB controllers come from qemu-vm.nix.
    # No explicit -display: QEMU picks GTK when available, and NixOS tests
    # run headless with the same options.
    "-audiodev none,id=snd0"
    "-device ich9-intel-hda"
    "-device hda-duplex,audiodev=snd0"
  ];

  networking.hostName = "root-qemu";
  networking.firewall.enable = true;
  networking.firewall.allowedTCPPorts = [ 22 ];

  # Root access is by SSH key only: no console autologin and no password.
  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = false;
    settings.KbdInteractiveAuthentication = false;
  };
  users.mutableUsers = false;
  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJNGfya7ay6x1FpliIVPU++OLyXt7ImdFkmRUIjLJ4Ke qemu-root"
  ];
  # Shared PipeWire directory: owned by the audio domain's pipewire user.
  # The graphic domain's audio-clients group may traverse it, and a default
  # ACL gives it rw on the sockets the audio domain creates there. Nobody
  # in graphic (root included) maps to the owner, so it cannot replace them.
  systemd.tmpfiles.rules = [
    "d /run/domain-pipewire 0750 ${audioPipewire} ${audioPipewire} -"
    "d /run/domain-pipewire/pulse 0750 ${audioPipewire} ${audioPipewire} -"
    "a+ /run/domain-pipewire - - - - g:${graphicAudioClients}:x,d:g:${graphicAudioClients}:rw"
    "a+ /run/domain-pipewire/pulse - - - - g:${graphicAudioClients}:x,d:g:${graphicAudioClients}:rw"
    "d /run/domain-enter 0750 root graphic-domain-admins -"
  ];

  # domain-enter broker. Per target, two sockets in /run/domain-enter, which
  # is bind-mounted read-only into the graphic domain:
  #   <target>      interactive root shell (`machinectl shell` on a pty)
  #   <target>.run  one command: the first line received is run with
  #                 `sh -lc` (login environment) via `systemd-run --pipe`;
  #                 stdin/stdout pass through
  # Access is limited to graphic's domain-admins group (mapped host gid).
  # systemd names every connection's service after the caller's pid and uid,
  # and run requests are logged, so the journal records who did what where.
  users.groups.graphic-domain-admins.gid = hostId "graphic" ids.domainAdminsGid;

  systemd.sockets = lib.listToAttrs (lib.concatMap (t: [
    (lib.nameValuePair "domain-enter-${t}" (enterSocket t "${t}" "shell"))
    (lib.nameValuePair "domain-enter-${t}-run" (enterSocket t "${t}.run" "command"))
  ]) enterTargets);

  systemd.services = lib.listToAttrs (lib.concatMap (t: [
    (lib.nameValuePair "domain-enter-${t}@" (enterService t "shell session"
      "${pkgs.socat}/bin/socat STDIO EXEC:'${config.systemd.package}/bin/machinectl shell root@${t}',pty,setsid,ctty,stderr,sane"))
    (lib.nameValuePair "domain-enter-${t}-run@" (enterService t "command"
      "${enterRun t} %i"))
  ]) enterTargets);

  # Device nodes are root-owned on the host and appear as nobody inside a
  # user namespace. Grant each owning domain's mapped users access; the
  # containers' cgroup device rules still apply on top.
  services.udev.extraRules = let
    grant = users: ''RUN+="${setfacl} -m ${lib.concatMapStringsSep "," (u: "u:${toString u}:rw") users} $env{DEVNAME}"'';
  in ''
    SUBSYSTEM=="drm", KERNEL=="card[0-9]*|renderD[0-9]*", ENV{DEVNAME}=="?*", ${grant [ (hostId "graphic" 0) ]}
    SUBSYSTEM=="input", KERNEL=="event[0-9]*", ENV{DEVNAME}=="?*", ${grant [ (hostId "graphic" 0) ]}
    SUBSYSTEM=="sound", ENV{DEVNAME}=="?*", ${grant [ (hostId "audio" 0) (hostId "audio" ids.pipewireId) ]}
    SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{DEVNAME}=="?*", ${grant [ (hostId "peripheral" 0) ]}
  '';

  environment.systemPackages = with pkgs; [
    util-linux
    acl
    procps
    iproute2
  ];

  documentation.enable = false;
  security.sudo.enable = false;

  # Keep the root partition deliberately free of a desktop stack.
  services.xserver.enable = false;

}
