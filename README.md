# NixOS root/QM prototype

This flake is a QEMU-first prototype of the AutoSD mixed-criticality idea:
the root NixOS system owns and limits a separate `qm` systemd-nspawn
container. The root system has no desktop stack; QM contains a minimal Weston
Wayland graphics smoke-test service.

This is not a safety-certified implementation and does not reproduce AutoSD's
special QM SELinux policy. The `/dev/dri/renderD128` device rule is intentional
and is the only graphics device exception. Weston uses its headless backend in
the automated test, so the test does not require a physical GPU.

## Build and test

```sh
nix flake check
nix build .#nixosConfigurations.qemu.config.system.build.toplevel
nix build .#checks.aarch64-linux.qm
```

To boot the generated VM:

```sh
nix run .#runvm
```

Inside the VM, inspect the boundary with:

```sh
systemctl status container@qm.service
machinectl list
machinectl shell qm
machinectl shell qm /bin/systemctl status qm-graphics.service
machinectl shell qm /bin/ls -l /run/weston/wayland-0
```

The initial container uses a private network, container user isolation, cgroup limits,
and a closed device policy. The QEMU profile passes the virtio GPU into QM,
where Weston uses the DRM backend and is visible in the default QEMU window.
Nested Podman is deliberately not enabled until this base boundary and
graphics smoke test are stable.
