# NixOS multi-domain QEMU prototype

This flake prototypes a mixed-criticality layout with separate systemd-nspawn
containers for the graphic, audio, network, and peripheral domains. Disk
partitions are intentionally omitted: the QEMU root uses a temporary root
filesystem.

The root domain owns boot, SSH, container lifecycle, and resource limits. The
graphic domain owns Weston and the virtual DRM/input devices. The audio domain
owns PipeWire and ALSA. The network domain is the network gateway prototype,
and the peripheral domain owns USB/udev access.

This is not a safety-certified implementation. Device access and cross-domain
interfaces are still experimental, and the current QEMU prototype does not yet
implement a production socket broker between graphic and audio domains.

## Build and test

```sh
nix flake check
nix build .#nixosConfigurations.qemu.config.system.build.vm
```

Run the VM with a visible QEMU window:

```sh
QEMU_NET_OPTS='hostfwd=tcp:127.0.0.1:2222-:22' nix run .#runvm
```

The root SSH key is `.secrets/qemu-root` when present. Inspect domains with:

```sh
systemctl status container@graphic.service container@audio.service \
  container@network.service container@peripheral.service
systemctl -M graphic status graphic-session
systemctl -M audio status pipewire
```

The graphic domain uses a private veth (`192.168.100.2`) and routes through
the network domain at `192.168.100.1`. The network domain owns forwarding and
NAT policy, while the root retains the QEMU uplink. DNS is explicitly set to
QEMU's `10.0.2.3` resolver. This gateway path is boot-tested: all four domains
start, graphic reaches the network gateway, DNS resolves, and HTTPS connectivity
works. PipeWire remains exposed through its explicit shared Unix socket.
