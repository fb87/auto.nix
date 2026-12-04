# NixOS multi-domain QEMU prototype

This flake prototypes a mixed-criticality layout with separate systemd-nspawn
containers for the graphic, audio, network, and peripheral domains. Disk
partitions are intentionally omitted: the QEMU root is a tmpfs
(`virtualisation.diskImage = null`), so no state survives a reboot.

The root domain owns boot, SSH, container lifecycle, and resource limits. The
graphic domain owns Weston and the virtual DRM/input devices. The audio domain
owns PipeWire and ALSA. The network domain is the network gateway prototype,
and the peripheral domain owns USB/udev access.

This is not a safety-certified implementation. Device access and cross-domain
interfaces are still experimental.

## Build and test

```sh
nix flake check
nix build .#nixosConfigurations.qemu.config.system.build.vm
```

Run the VM with a visible QEMU window:

```sh
QEMU_NET_OPTS='hostfwd=tcp:127.0.0.1:2222-:22' nix run .#runvm
```

There is no console login and no password anywhere: the root VM accepts only
the SSH key `.secrets/qemu-root`, and domain accounts are locked. Log in with:

```sh
ssh -i .secrets/qemu-root -p 2222 root@127.0.0.1
```

Inspect domains from the root VM with:

```sh
systemctl status container@graphic.service container@audio.service \
  container@network.service container@peripheral.service
systemctl -M graphic status graphic-session
systemctl -M audio status pipewire
```

Network topology:

```
graphic (192.168.100.2) ── br-graphic ── lan-graphic (192.168.100.1)
                          (root bridge,      network domain
                           no root address)  NAT + forward policy
                                             eth0 (10.10.0.2)
                                               │
                                     root ve-network (10.10.0.1)
                                     NAT for 10.10.0.2 only ── uplink
```

The network domain has its own network namespace and owns graphic's
forwarding policy and NAT. The root keeps the QEMU uplink and SSH, NATs only
the network domain's uplink address, has no address on the graphic segment,
and refuses new connections from `ve-network`. Audio and peripheral have no
network path.

`nix flake check` runs a VM test that checks this path (graphic reaches an
outside node through both NAT hops), that the root cannot reach or be reached
from the domains, and the device isolation of each domain. The test has no
internet access, so DNS and HTTPS through QEMU's resolver (`10.0.2.3`) are
only exercised in the interactive VM.

Audio is shared through `/run/domain-pipewire`, bind-mounted into the audio
and graphic domains only. The audio domain's PipeWire declares
`/run/domain-pipewire/pipewire-0` as an extra native-protocol socket and
pipewire-pulse adds `/run/domain-pipewire/pulse/native`; both are
socket-activated from dedicated units owned by `pipewire:audio-clients`
(`0660`, directory `0750`). The `audio-clients` gid is fixed in
`modules/shared-ids.nix` and defined in both domains, since containers share
the host's user namespace; graphic users in that group (e.g. `dao`) can play
audio, others cannot. Weston runs as `dao`; only seatd runs as root in the
graphic domain. Root inside a domain is still trusted with that domain's
shared resources: without user namespaces it can always assume the
`pipewire` uid or `audio-clients` gid. The privileged `pipewire-0-manager` socket stays in the
audio domain's private `/run/pipewire`. The VM test plays a stream from
graphic and checks that the ALSA device in the audio domain is running.
