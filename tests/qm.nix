{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "multi-domain-isolation";

  nodes.machine = { ... }: {
    imports = [
      ../hosts/qemu/configuration.nix
      ../modules/domains.nix
    ];
    virtualisation.memorySize = 2048;
  };

  testScript = ''
    def run(domain, cmd):
        return f"nixos-container run {domain} -- sh -c '{cmd}'"

    def can_open(domain, path):
        # Opening the node exercises the container's cgroup device policy,
        # not just the presence of the file.
        return run(domain, f"exec 3<{path}")

    start_all()
    machine.wait_for_unit("multi-user.target")
    for d in ["graphic", "audio", "network", "peripheral"]:
        machine.wait_for_unit(f"container@{d}.service")
    machine.succeed("machinectl status graphic audio network peripheral")

    with subtest("domain services are running"):
        machine.wait_until_succeeds("systemctl -M graphic is-active seatd", timeout=60)
        machine.wait_until_succeeds("systemctl -M graphic is-active graphic-session", timeout=60)
        machine.wait_until_succeeds("systemctl -M audio is-active pipewire.socket", timeout=60)
        machine.wait_until_succeeds(run("graphic", "test -S /run/weston/wayland-0"), timeout=60)

    with subtest("graphic domain owns DRM"):
        machine.succeed(can_open("graphic", "/dev/dri/card0"))
        for d in ["audio", "network", "peripheral"]:
            machine.fail(run(d, "test -e /dev/dri/card0"))
            machine.fail(can_open(d, "/dev/dri/card0"))

    with subtest("audio domain owns ALSA"):
        machine.succeed("test -c /dev/snd/controlC0")
        machine.succeed(can_open("audio", "/dev/snd/controlC0"))
        machine.succeed(run("audio", "aplay -l | grep -q card"))
        for d in ["graphic", "network", "peripheral"]:
            machine.fail(can_open(d, "/dev/snd/controlC0"))

    with subtest("peripheral domain owns USB"):
        machine.succeed("test -c /dev/bus/usb/001/001")
        machine.succeed(can_open("peripheral", "/dev/bus/usb/001/001"))
        # 1d6b = Linux Foundation root hubs; exits non-zero if libusb sees none.
        machine.succeed(run("peripheral", "lsusb -d 1d6b:"))
        for d in ["graphic", "audio", "network"]:
            machine.fail(can_open(d, "/dev/bus/usb/001/001"))

    with subtest("input devices are only granted to graphic"):
        for d in ["audio", "network", "peripheral"]:
            machine.fail(run(d, "ls /dev/input/event* >/dev/null 2>&1"))
  '';
}
