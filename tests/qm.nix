{ nixpkgs, system }:
let
  targetSystem = system;
  pkgs = import nixpkgs { system = targetSystem; };
in
(import "${nixpkgs}/nixos/tests/make-test-python.nix" {
  system = targetSystem;
  inherit pkgs;
}) {
  name = "qm-container-isolation";
  nodes.machine = { ... }:
    {
      imports = [
        ../hosts/qemu/configuration.nix
        ../modules/qm-container.nix
        ../modules/qm-graphics.nix
      ];
      virtualisation.memorySize = 1024;
    };

  testScript = ''
    start_all()
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("container@qm.service")
    machine.succeed("machinectl status qm")
    machine.succeed("machinectl shell qm /bin/systemctl is-system-running", timeout=30)
    machine.succeed("machinectl shell qm /bin/systemctl is-active qm-graphics.service", timeout=30)
    machine.succeed("machinectl shell qm /bin/sh -c 'test -S /run/weston/wayland-0'")
    machine.succeed("systemctl show container@qm.service -p MemoryMax --value | grep -q 536870912")
    machine.fail("machinectl shell qm /bin/test -e /etc/shadow-of-root")
  '';
}
