{ nixpkgs, system }:
let
  targetSystem = system;
  pkgs = import nixpkgs { system = targetSystem; };
in
(import "${nixpkgs}/nixos/tests/make-test-python.nix" {
  system = targetSystem;
  inherit pkgs;
}) {
  name = "multi-domain-isolation";
  nodes.machine = { ... }:
    {
      imports = [
        ../hosts/qemu/configuration.nix
        ../modules/domains.nix
      ];
      virtualisation.memorySize = 2048;
    };

  testScript = ''
    start_all()
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("container@graphic.service")
    machine.wait_for_unit("container@audio.service")
    machine.wait_for_unit("container@network.service")
    machine.wait_for_unit("container@peripheral.service")
    machine.succeed("machinectl status graphic audio network peripheral")
    machine.succeed("machinectl shell graphic /bin/systemctl is-active graphic-session", timeout=60)
    machine.succeed("machinectl shell graphic /bin/systemctl is-active seatd", timeout=30)
    machine.succeed("machinectl shell audio /bin/systemctl is-active pipewire", timeout=30)
    machine.succeed("machinectl shell graphic /bin/test -e /dev/dri/card0")
    machine.succeed("machinectl shell graphic /bin/test -S /run/weston/wayland-0")
    machine.fail("machinectl shell audio /bin/test -e /dev/dri/card0")
    machine.fail("machinectl shell network /bin/test -e /dev/dri/card0")
    machine.fail("machinectl shell peripheral /bin/test -e /dev/dri/card0")
  '';
}
