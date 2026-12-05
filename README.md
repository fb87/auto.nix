# NixOS multi-domain QEMU prototype

## Layout

- `modules/auto-nix/` (`nixosModules.default`): the generic machinery, driven
  by options: `autoNix.domains.<name>` (containers, user namespaces,
  resources, hardening, device grants), `autoNix.audioSharing` (PipeWire
  shared from one domain to others) and `autoNix.domainEnter` (the
  `domain-enter` broker). Other hosts import this module.
- `hosts/qemu/`: the QEMU prototype built on it: root VM and network
  topology (`configuration.nix`), the four domains (`domains.nix`,
  `domains/*.nix`) and self-deployment (`self-deploy.nix`).
- `pkgs/`: `deploy` and the `domain-enter` client. `tests/qm.nix`: the VM test.

This flake prototypes a mixed-criticality layout with separate systemd-nspawn
containers for the graphic, audio, network, and peripheral domains. Disk
partitions are intentionally omitted: the QEMU root is a tmpfs
(`virtualisation.diskImage = null`), so no state survives a reboot.

The root domain owns boot, the nix store, container lifecycle and resource
limits, and has no network at all. The graphic domain owns Weston, the
virtual DRM/input devices and the user (`dao`, with SSH). The audio domain owns
PipeWire and ALSA. The network domain owns the uplink, routing, NAT and DNS,
and the peripheral domain owns USB/udev access.

This is not a safety-certified implementation. Device access and cross-domain
interfaces are still experimental.

## Build and test

```sh
nix flake check
nix build .#nixosConfigurations.qemu.config.system.build.vm
```

`nix flake check` builds and runs the VM test for the current system only.
CI (`.github/workflows/check.yml`) runs it on x86_64-linux with KVM for every
push to `main` and every pull request.

Run the VM with a visible QEMU window:

```sh
QEMU_NET_OPTS='hostfwd=tcp:127.0.0.1:2222-:22' nix run .#runvm
```

There is no console login and no password. The root has no network, so SSH
goes to `dao` in the graphic domain (forwarded by the network domain) with the
key `.secrets/qemu-root`:

```sh
ssh -i .secrets/qemu-root -p 2222 dao@127.0.0.1
```

## Changing the configuration

All domains are declared in the root's configuration, so one switch updates
everything. Members of graphic's `domain-admins` (e.g. `dao`) switch the
system with `domain-switch`; the root builds and activates:

```sh
domain-switch build | dry-activate | test | switch | boot   # the root's flake
domain-switch switch /nix/store/...-nixos-system-...       # a prebuilt system
domain-switch rollback
```

From a development machine, `deploy` does the same remotely:

```sh
nix run .#deploy -- --action dry-activate   # preview: which units/domains restart
nix run .#deploy                            # build, copy, switch
```

It builds `.#nixosConfigurations.qemu-<this system>`, copies it with
`nix copy` as `dao` (a trusted user of the root's nix-daemon) and runs
`domain-switch <action> <system>` over SSH (defaults: `dao@127.0.0.1:2222`,
key `.secrets/qemu-root`; see `deploy --help`). A domain restarts only if its
own configuration changed (graphic not even then); the others keep running.
Activation runs in its own transient unit on the root, so restarts during a
switch cannot interrupt it; requests are logged (`journalctl -t
domain-switch`). The root is a tmpfs, so a switched configuration lasts until
the next reboot; rebuild the VM image (`nix run .#runvm`) to make it the
default.

### Self-deployment

The root carries an editable copy of this flake at `/etc/nixos`, which `dao`
edits in graphic at `~/nixos-config`; `domain-switch` without a system path
builds it:

```sh
ssh -i .secrets/qemu-root -p 2222 dao@127.0.0.1
vi ~/nixos-config/hosts/qemu/domains/audio.nix
domain-switch switch
```

The copy lives on a separate persistent disk, `nixos-config.qcow2`, created
next to where the VM is started (or at `$NIX_CONFIG_IMAGE`). It is formatted
and seeded from the flake on first boot and never overwritten after that, so
edits survive reboots; delete the image to start over. The flake's locked
inputs are in the store, so evaluation works offline, and an unedited copy
evaluates to exactly the running system. As with `deploy`, a switched system
lasts until reboot: copy your edits back into this repository and rebuild to
make them permanent.

Every domain sees the root's nix-daemon socket (the NixOS container module
binds it in), but the daemon only accepts root and graphic's `dao`; other
domains are refused.

Inspect domains from the root VM with:

```sh
systemctl status container@graphic.service container@audio.service \
  container@network.service container@peripheral.service
systemctl -M graphic status graphic-session
systemctl -M audio status pipewire
```

Network topology (`autoNix.network`):

```
QEMU user net ── eth0 ── network domain ── lan-graphic (192.168.100.1)
                         routing, NAT,             │ br-graphic (root bridge,
                         DNS, forward policy       │ no root address)
                                                   graphic (192.168.100.2)
root: loopback only
```

The network domain owns the physical uplink (moved into its namespace),
masquerades the segments towards it, serves DNS to them, and forwards by
default-deny: graphic out to the uplink, and inbound only SSH (port 22) to
graphic. The root has no addresses, routes or NICs. Audio and peripheral have
no network path.

`nix flake check` runs a VM test that checks this path (graphic reaches an
outside node by name through the network domain), that the root has no
network, that only SSH reaches graphic from outside, and the device isolation
of each domain. The test has no
internet access, so DNS and HTTPS through QEMU's resolver (`10.0.2.3`) are
only exercised in the interactive VM.

Audio is shared through `/run/domain-pipewire`, bind-mounted into the audio
and graphic domains only. The audio domain's PipeWire declares
`/run/domain-pipewire/pipewire-0` as an extra native-protocol socket and
pipewire-pulse adds `/run/domain-pipewire/pulse/native`; both are
socket-activated from dedicated units owned by the audio domain's `pipewire`
user (`0660`). The privileged `pipewire-0-manager` socket stays in the audio
domain's private `/run/pipewire`. The VM test plays a stream from graphic and
checks that the ALSA device in the audio domain is running.

## Hardening and resources

Each domain is defined once, as `autoNix.domains.<name>` in
`hosts/qemu/domains.nix` (container, cgroup resources, nspawn settings and
device grants together); `modules/auto-nix/domains.nix` turns that into
containers, units and udev rules.

Hardening, applied through per-domain `/etc/systemd/nspawn/<name>.nspawn`
files, which systemd-nspawn reads for each machine:

| Domain | Socket families | Also, in every domain |
|---|---|---|
| graphic, network | `AF_UNIX AF_NETLINK AF_INET AF_INET6` | no new privileges; syscall deny list `@clock @cpu-emulation @debug @module @obsolete @raw-io @swap` on top of nspawn's default filter |
| audio, peripheral | `AF_UNIX AF_NETLINK` | |

These apply to processes started by the domain's own systemd (services,
`domain-enter`, `systemd-run -M`). `nixos-container run` on the root VM enters
a domain's namespaces with `nsenter` and is not subject to them.

Resources and health (set on the `container@<domain>` units; nspawn ignores
`--property=` for NixOS containers because they run with `--keep-unit`):

| Domain | CPUs | CPU weight | Memory max / protected | OOM score | Restart on config change |
|---|---|---|---|---|---|
| audio | 1 (reserved) | 1000 | 256M / 128M | -500 | yes |
| network | 0 | 200 | 256M / – | -200 | yes |
| graphic | 0 | 100 | 1G / – | 0 | no: `systemctl restart container@graphic` |
| peripheral | 0 | 50 | 256M / – | 300 | yes |

The VM has two CPUs; CPU 1 is reserved for audio, so audio keeps its CPU while
other domains are saturated (the VM test burns two loops in graphic and checks
audio still gets nearly all of its CPU time). A crashed domain is restarted
after 2 s, up to 5 times in 2 minutes; the other domains are unaffected.

## User namespaces

Each domain runs in its own user namespace with a fixed range
(`autoNix.domains.<name>.uidBase` in `hosts/qemu/domains.nix`): container
uid/gid N is host uid/gid
`base + N`, with bases `0x80000` (graphic), `0x90000` (audio), `0xA0000`
(network) and `0xB0000` (peripheral). Root inside a domain is an unprivileged
host user and has no authority over files owned by other domains or the root.

Cross-domain resources are therefore granted to mapped host IDs explicitly:

- `/run/domain-pipewire` is owned by audio's `pipewire` (`0x90000 + 323`). An
  ACL lets graphic's `audio-clients` group (`0x80000 + 2001`) traverse it, and
  a default ACL gives that group rw on the sockets audio creates there. Graphic
  users in `audio-clients` (e.g. `dao`) can play audio; graphic root cannot
  connect without joining that group, and no one in graphic, root included,
  can replace, remove or chmod the sockets, even by assuming uid 323.
- Device nodes are root-owned on the host, so udev rules on the root VM add
  ACLs for the owning domain's mapped users (DRM/input → graphic root, ALSA →
  audio root and `pipewire`, USB → peripheral root). The cgroup device rules
  still apply on top.

`--private-users` is passed to nspawn directly instead of through the NixOS
`privateUsers` option, which would also idmap the `/nix/store` bind mount; the
VM's virtiofs store cannot be idmapped. Store files therefore appear as
`nobody:nogroup` inside the domains, which is fine for a read-only store.

Weston runs as `dao`; only seatd runs as root in the graphic domain.

## Entering other domains from graphic

Members of graphic's `domain-admins` group (e.g. `dao`) can get root in the
audio, network and peripheral domains:

```sh
domain-enter                      # list targets
domain-enter audio                # interactive root shell (needs a terminal)
domain-enter audio -- systemctl status pipewire   # one command (sh -lc)
journalctl -b | domain-enter network -- grep -c x # stdin passes through
```

Domains cannot reach each other's namespaces, so this goes through a broker
on the root VM: per target, sockets `/run/domain-enter/<target>` (shell, via
`machinectl shell`) and `<target>.run` (command, via `systemd-run --pipe`),
owned by graphic's mapped `domain-admins` gid and bind-mounted read-only into
graphic only. The root VM is deliberately not a target. Each connection runs
as its own unit named after the caller's pid and uid, and commands are logged
(`journalctl -t domain-enter` on the root VM). In command mode the remote
command's stdout and stderr arrive on the caller's stdout and stderr, and its
exit status is returned (the broker frames both streams and the status over
the socket; the client demultiplexes them).
