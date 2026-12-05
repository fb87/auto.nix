{ pkgs, selfDeploy, qemuToplevel }:
let
  sshKeys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
in
pkgs.testers.runNixOSTest {
  name = "multi-domain-isolation";

  nodes.machine = { lib, ... }: {
    imports = [
      ../hosts/qemu/configuration.nix
      selfDeploy
    ];
    # The plain configuration the in-VM self-deploy evaluation must match.
    # In the real VM it is the running system; here the running system is
    # the test-instrumented one, so register the plain one explicitly.
    system.extraDependencies = [ qemuToplevel ];
    # The network domain owns both of the test VM's NICs: eth0 (QEMU user
    # network, DHCP) and eth1 (the test VLAN, 192.168.1.1). The root keeps
    # none, so the test framework's own address setup for eth1 is dropped.
    networking.interfaces = lib.mkForce { };
    autoNix.network.uplinks = lib.mkForce [ "eth0" "eth1" ];
    autoNix.network.dns.hosts."outside.test" = "192.168.1.2";
    autoNix.domains.network.config = {
      networking.interfaces.eth1.ipv4.addresses = [ { address = "192.168.1.1"; prefixLength = 24; } ];
    };
    # Test-only deploy key (RFC 9500 test key from nixpkgs) for dao, who
    # deploys through the graphic domain.
    autoNix.domains.graphic.config = {
      users.users.dao.openssh.authorizedKeys.keys = [ sshKeys.snakeOilPublicKey ];
    };
    # The configuration the deploy test switches to: identical except for
    # the audio domain, so only that domain should restart.
    # Audio and graphic change; audio restarts, graphic (restartIfChanged =
    # false) keeps running until restarted explicitly.
    specialisation.audio-v2.configuration = {
      containers.audio.config.environment.etc."domain-generation".text = "audio-v2";
      containers.graphic.config.environment.etc."domain-generation".text = "graphic-v2";
    };
  };

  # Stands in for the internet on the network domain's uplink (vlan 1,
  # 192.168.1.2) and for the developer machine that deploys.
  nodes.outside = { nodes, ... }: {
    environment.systemPackages = [ (pkgs.callPackage ../pkgs/deploy.nix { }) ];
    environment.etc."deploy-key" = {
      source = sshKeys.snakeOilPrivateKey;
      mode = "0600";
    };
    # The prebuilt configuration to deploy must be in this node's store.
    system.extraDependencies = [
      nodes.machine.specialisation.audio-v2.configuration.system.build.toplevel
    ];
  };

  testScript = { nodes, ... }: ''
    def run(domain, cmd):
        return f"nixos-container run {domain} -- sh -c '{cmd}'"

    def can_open(domain, path):
        # Opening the node exercises the container's cgroup device policy,
        # not just the presence of the file.
        return run(domain, f"exec 3<{path}")

    start_all()
    outside.wait_for_unit("multi-user.target")
    machine.wait_for_unit("multi-user.target")
    for d in ["graphic", "audio", "network", "peripheral"]:
        try:
            machine.wait_for_unit(f"container@{d}.service")
        except Exception:
            print(machine.execute(f"journalctl -b --no-pager -u container@{d}.service | tail -60")[1])
            raise
    machine.succeed("machinectl status graphic audio network peripheral")

    with subtest("domain services are running"):
        machine.wait_until_succeeds("systemctl -M graphic is-active seatd", timeout=60)
        machine.wait_until_succeeds("systemctl -M graphic is-active graphic-session", timeout=60)
        machine.wait_until_succeeds("systemctl -M audio is-active pipewire.socket", timeout=60)
        machine.wait_until_succeeds(run("graphic", "runuser -u dao -- test -S /run/weston/wayland-0"), timeout=60)

    with subtest("nothing runs as root that does not need to"):
        machine.succeed(run("graphic", "pgrep -u dao -x weston"))
        machine.fail(run("graphic", "pgrep -u root -x weston"))

    with subtest("each domain runs in its own user namespace"):
        bases = {"graphic": 524288, "audio": 589824, "network": 655360, "peripheral": 720896}
        for d, base in bases.items():
            # Container uid 0 is host uid <base>.
            machine.succeed(run(d, f"grep -Eq \"^ +0 +{base} +65536$\" /proc/self/uid_map"))
        machine.succeed(f"pgrep -u {bases['graphic']} -x seatd")
        machine.succeed(f"pgrep -u {bases['graphic'] + 1000} -x weston")

    with subtest("domains are hardened: no new privileges, syscall filter, address families"):
        # nixos-container run enters the namespaces with nsenter and so does
        # not inherit the domain's restrictions; check the domain's own PID 1
        # and run probes as children of it (as domain-enter does).
        def inside(d, cmd):
            return f"systemd-run -M {d} --wait --pipe --quiet -- /run/current-system/sw/bin/bash -lc '{cmd}'"
        for d in ["graphic", "audio", "network", "peripheral"]:
            status = machine.succeed(run(d, "grep -E \"^(NoNewPrivs|Seccomp):\" /proc/1/status"))
            assert "NoNewPrivs:\t1" in status, f"{d}: {status!r}"
            assert "Seccomp:\t2" in status, f"{d}: {status!r}"
        # IP sockets only where there is a network path; AF_UNIX everywhere.
        for d, ip in [("graphic", True), ("network", True), ("audio", False), ("peripheral", False)]:
            out = machine.succeed(inside(d, "{ exec 3<>/dev/tcp/127.0.0.1/9; } 2>&1; true"))
            if ip:
                assert "Connection refused" in out, f"{d}: {out!r}"
            else:
                assert "Address family not supported" in out, f"{d}: {out!r}"
            machine.succeed(inside(d, "systemctl is-system-running --wait | grep -Eqx \"running|degraded\""))
        # The settings come from the per-domain .nspawn files (the syscall
        # deny list cannot be told apart behaviourally: those calls also fail
        # for lack of host capabilities in a user namespace).
        machine.succeed("grep -qx \"RestrictAddressFamilies=AF_UNIX AF_NETLINK\" /etc/systemd/nspawn/audio.nspawn")
        machine.succeed("grep -qx \"SystemCallFilter=~@clock @cpu-emulation @debug @module @obsolete @raw-io @swap\" /etc/systemd/nspawn/audio.nspawn")

    with subtest("resource limits are applied to the domains' cgroups"):
        def cg(d):
            return "/sys/fs/cgroup" + machine.succeed(
                f"systemctl show -p ControlGroup --value container@{d}.service").strip()
        expected = {
            # domain: (memory.max, memory.low, pids.max, cpu.weight, cpuset, oom_score_adj)
            "graphic": (str(1 << 30), "0", "512", "100", "0", "0"),
            "audio": (str(256 << 20), str(128 << 20), "256", "1000", "1", "-500"),
            "network": (str(256 << 20), "0", "256", "200", "0", "-200"),
            "peripheral": (str(256 << 20), "0", "256", "50", "0", "300"),
        }
        machine.succeed("test $(nproc) -eq 2")
        for d, (mem, low, pids, weight, cpus, oom) in expected.items():
            base = cg(d)
            got = machine.succeed(
                f"cat {base}/memory.max {base}/memory.low {base}/pids.max {base}/cpu.weight {base}/cpuset.cpus.effective"
            ).split()
            assert got == [mem, low, pids, weight, cpus], f"{d}: {got}"
            assert machine.succeed(run(d, "cat /proc/1/oom_score_adj")).strip() == oom, d

    with subtest("audio keeps its reserved CPU while graphic is saturated"):
        import time
        def usage(d):
            return int(machine.succeed(f"grep ^usage_usec {cg(d)}/cpu.stat").split()[1])
        burn = "/run/current-system/sw/bin/timeout {} /run/current-system/sw/bin/sh -c \"while :; do :; done\""
        for i in [1, 2]:
            machine.succeed(f"systemd-run -M graphic --collect --unit=burn{i} -- {burn.format(12)}")
        machine.sleep(1)
        a0, g0, t0 = usage("audio"), usage("graphic"), time.monotonic()
        machine.succeed(f"systemd-run -M audio --wait --collect --quiet -- {burn.format(4)} || true")
        a1, g1, t1 = usage("audio"), usage("graphic"), time.monotonic()
        audio_s, graphic_s, elapsed = (a1 - a0) / 1e6, (g1 - g0) / 1e6, t1 - t0
        print(f"over {elapsed:.2f}s: audio used {audio_s:.2f}s CPU, graphic {graphic_s:.2f}s")
        # Audio gets (nearly) all of its CPU despite two busy loops in graphic,
        # and graphic stays confined to one CPU.
        assert audio_s >= 3.2, f"audio got only {audio_s:.2f}s of ~4s"
        assert graphic_s <= elapsed * 1.1 + 0.2, f"graphic used {graphic_s:.2f}s in {elapsed:.2f}s"
        for i in [1, 2]:
            machine.execute(f"systemctl -M graphic stop burn{i}.service")

    with subtest("a crashed domain is restarted, the others keep running"):
        def inv(d):
            return machine.succeed(f"systemctl show -p InvocationID --value container@{d}.service").strip()
        before = {d: inv(d) for d in ["graphic", "audio", "network", "peripheral"]}
        machine.succeed("systemctl kill -s KILL container@audio.service")
        machine.wait_until_succeeds(
            f"systemctl is-active container@audio.service && test $(systemctl show -p InvocationID --value container@audio.service) != {before['audio']}",
            timeout=60,
        )
        machine.wait_until_succeeds("systemctl -M audio is-active pipewire.socket", timeout=60)
        for d in ["graphic", "network", "peripheral"]:
            assert inv(d) == before[d], f"{d} restarted"

    with subtest("logins and root filesystem"):
        machine.succeed("findmnt -n -o FSTYPE / | grep -qx tmpfs")
        machine.fail("systemctl cat getty@tty1.service | grep -q autologin")
        # No remote logins to the root at all (it has no network); SSH is
        # graphic's, for dao: passwords allowed, root logins not.
        machine.fail("systemctl cat sshd.service")
        machine.succeed(run("graphic", "grep -qx \"PasswordAuthentication yes\" /etc/ssh/sshd_config"))
        machine.succeed(run("graphic", "grep -qx \"PermitRootLogin no\" /etc/ssh/sshd_config"))
        # Domain accounts are locked (the root VM's own root password is
        # replaced by the test framework, so it is checked at eval time).
        for d in ["graphic", "audio", "network", "peripheral"]:
            machine.succeed(run(d, "getent shadow root | cut -d: -f2 | grep -q ^[!*]"))
        machine.succeed(run("graphic", "getent shadow dao | cut -d: -f2 | grep -q ^[!*]"))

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

    with subtest("graphic reaches audio only via the shared PipeWire sockets"):
        pw = "/run/domain-pipewire/pipewire-0"
        pulse = "unix:/run/domain-pipewire/pulse/native"
        as_dao = "runuser -u dao --"
        as_nobody = "setpriv --reuid=nobody --regid=nogroup --clear-groups --"
        # Even graphic root posing as audio's pipewire uid/gid is a different
        # host user, so it is not the owner of the shared directory or sockets.
        as_fake_pipewire = "setpriv --reuid=323 --regid=323 --clear-groups --"
        # Native protocol: graphic sees the audio domain's PipeWire core.
        machine.wait_until_succeeds(
            run("graphic", f"{as_dao} timeout 10 pw-dump -r {pw} | grep -q PipeWire:Interface:Core"),
            timeout=90,
        )
        # Pulse protocol: graphic sees the ALSA sink owned by the audio domain.
        machine.wait_until_succeeds(
            run("graphic", f"{as_dao} timeout 10 pactl -s {pulse} list short sinks | grep -q alsa_output"),
            timeout=90,
        )
        # A stream from graphic reaches the sound card in the audio domain.
        machine.succeed(run("graphic", f"{as_dao} timeout 6 pacat -s {pulse} /dev/zero >/dev/null 2>&1 &"))
        machine.wait_until_succeeds(
            run("audio", "grep -q RUNNING /proc/asound/card0/pcm0p/sub0/status"), timeout=5
        )
        # Access is decided by graphic's audio-clients group, not by root.
        machine.fail(run("graphic", f"{as_nobody} timeout 10 pw-dump -r {pw}"))
        machine.fail(run("graphic", f"{as_nobody} timeout 10 pactl -s {pulse} info"))
        machine.fail(run("graphic", f"timeout 10 pactl -s {pulse} info"))
        for who in [as_dao, "", as_fake_pipewire]:
            machine.fail(run("graphic", f"{who} touch /run/domain-pipewire/x"))
            machine.fail(run("graphic", f"{who} rm -f /run/domain-pipewire/pipewire-0"))
            machine.fail(run("graphic", f"{who} chmod 0666 /run/domain-pipewire/pipewire-0"))
        machine.succeed("test -S /run/domain-pipewire/pipewire-0")
        # Host view: owned by audio's pipewire (589824+323); graphic's
        # audio-clients (524288+2001) holds an inherited rw ACL entry.
        for sock in ["/run/domain-pipewire/pipewire-0", "/run/domain-pipewire/pulse/native"]:
            machine.succeed(f"stat -c %u:%g {sock} | grep -qx 590147:590147")
            machine.succeed(f"getfacl -n {sock} | grep -qx group:526289:rw-")
        # The privileged manager socket stays owner-only (no group/other write).
        machine.succeed(run("audio", "find /run/pipewire/pipewire-0-manager -user pipewire ! -perm /022 | grep -q ."))
        # The audio domain's sockets exist nowhere else.
        for d in ["network", "peripheral"]:
            machine.fail(run(d, "test -e /run/domain-pipewire"))
        machine.fail(run("graphic", "test -e /run/pipewire/pipewire-0"))
        # The privileged manager socket stays private to the audio domain.
        machine.fail(run("graphic", "ls /run/domain-pipewire | grep -q manager"))

    with subtest("domain-enter: graphic domain-admins get root in other domains"):
        as_dao = "runuser -u dao --"
        dao_host_uid = 524288 + 1000
        for t in ["audio", "network", "peripheral"]:
            # Command mode: runs as root in the target.
            out = machine.succeed(run("graphic", f"{as_dao} domain-enter {t} -- echo ENTERED-\\$\\(hostname\\)-UID-\\$\\(id -u\\)"))
            assert out.strip() == f"ENTERED-{t}-UID-0", f"command mode in {t}: {out!r}"
            # Interactive mode on a pty (script(1)); input is sent once the
            # remote shell had time to start.
            machine.wait_until_succeeds(run(
                "graphic",
                f"(sleep 3; echo echo SHELL-\\$\\(hostname\\); sleep 1; echo exit) | {as_dao} timeout 20 script -qec \"domain-enter {t}\" /dev/null | grep -q SHELL-{t}",
            ), timeout=60)
            # Root VM journal: per-connection units carry the caller's mapped
            # uid, and run requests are logged with their command.
            machine.succeed(f"journalctl --no-pager -b | grep -Eq \"Started domain-enter shell session in the {t} domain .*UID {dao_host_uid}\"")
            machine.succeed(f"journalctl --no-pager -b -t domain-enter | grep -q \"run in {t} .*-{dao_host_uid}): echo ENTERED\"")
        # stdin passes through in command mode.
        out = machine.succeed(run("graphic", f"echo piped-in | {as_dao} domain-enter audio -- cat"))
        assert out.strip() == "piped-in", repr(out)
        # The remote exit status comes back; output is passed through byte
        # for byte, without the status trailer.
        for cmd, rc in [("true", 0), ("false", 1), ("exit 42", 42), ("exit 255", 255)]:
            out = machine.succeed(run("graphic", f"{as_dao} domain-enter network -- {cmd}; echo RC=$?"))
            assert out.strip().endswith(f"RC={rc}"), f"{cmd}: {out!r}"
        out = machine.succeed(run("graphic", f"{as_dao} domain-enter audio -- printf abc"))
        assert out == "abc", repr(out)
        out = machine.succeed(run("graphic", f"{as_dao} domain-enter audio -- head -c 100000 /dev/zero | wc -c"))
        assert out.strip() == "100000", repr(out)
        machine.succeed(f"journalctl --no-pager -b -t domain-enter | grep -q \"run in network .*-{dao_host_uid}): exit 42\"")
        # stdout and stderr arrive separately.
        both = "\"echo to-out; echo to-err >&2; echo more-out\""
        out = machine.succeed(run("graphic", f"{as_dao} domain-enter audio -- {both} 2>/dev/null"))
        assert out == "to-out\nmore-out\n", repr(out)
        out = machine.succeed(run("graphic", f"{as_dao} domain-enter audio -- {both} 2>&1 >/dev/null"))
        assert out == "to-err\n", repr(out)
        # Commands may also write to /dev/stdout and /dev/stderr by path.
        paths = "\"echo via-out > /dev/stdout; echo via-err > /dev/stderr\""
        out = machine.succeed(run("graphic", f"{as_dao} domain-enter peripheral -- {paths} 2>/tmp/err.txt; cat /tmp/err.txt"))
        assert out == "via-out\nvia-err\n", repr(out)
        # Large binary output on both streams survives intact.
        out = machine.succeed(run("graphic",
            f"{as_dao} domain-enter audio -- \"head -c 300000 /dev/urandom > /tmp/r; cat /tmp/r >&2; sha256sum < /tmp/r\" 2>/tmp/err.bin"
            " | cut -d\" \" -f1; sha256sum < /tmp/err.bin | cut -d\" \" -f1"))
        lines = out.split()
        assert len(lines) == 2 and lines[0] == lines[1], repr(out)
        # Interactive mode refuses piped input instead of losing it.
        machine.fail(run("graphic", f"echo exit | {as_dao} domain-enter audio"))
        # Only domain-admins: graphic root and other users are refused.
        for who in ["", "setpriv --reuid=nobody --regid=nogroup --clear-groups --"]:
            machine.fail(run("graphic", f"{who} domain-enter audio -- true"))
        # No way into the root VM or back into graphic, and nothing to tamper with.
        for t in ["root", "graphic", "../domain-pipewire", "audio.run"]:
            machine.fail(run("graphic", f"{as_dao} domain-enter {t} -- true"))
        machine.fail(run("graphic", f"{as_dao} touch /run/domain-enter/x"))
        machine.fail(run("graphic", "touch /run/domain-enter/x"))
        for d in ["audio", "network", "peripheral"]:
            machine.fail(run(d, "test -e /run/domain-enter"))

    with subtest("the root has no network; the network domain owns the uplinks"):
        # No addresses beyond loopback, no routes, no physical NICs.
        machine.fail("ip -o addr show scope global | grep -q inet")
        machine.succeed("test -z \"$(ip route show)\" && test -z \"$(ip -6 route show | grep -v ^fe80)\"")
        machine.fail("ip link show eth0")
        machine.fail("ip link show eth1")
        machine.fail("ping -c1 -W2 192.168.1.2")
        machine.fail("ping -c1 -W2 192.168.100.2")
        for nic in ["eth0", "eth1"]:
            machine.succeed(run("network", f"ip link show {nic}"))
        machine.wait_until_succeeds(run("network", "ip -o -4 addr show dev eth1 | grep -q 192.168.1.1/24"), timeout=30)

    with subtest("network domain is the gateway and DNS for graphic"):
        machine.succeed(run("network", "ip -o -4 addr show dev lan-graphic | grep -q 192.168.100.1/24"))
        machine.succeed(run("network", "test $(cat /proc/sys/net/ipv4/ip_forward) = 1"))
        machine.succeed(run("graphic", "ip route show default | grep -q \"via 192.168.100.1 dev eth0\""))
        machine.succeed(run("graphic", "grep -qx \"nameserver 192.168.100.1\" /etc/resolv.conf"))
        machine.wait_until_succeeds(run("graphic", "ping -c1 -W2 192.168.100.1"), timeout=30)
        # graphic -> network (NAT) -> outside, by name via the network domain's DNS
        machine.wait_until_succeeds(run("graphic", "getent hosts outside.test | grep -q 192.168.1.2"), timeout=30)
        machine.wait_until_succeeds(run("graphic", "ping -c1 -W2 outside.test"), timeout=30)
        machine.succeed(run("network", "ping -c1 -W2 192.168.1.2"))

    with subtest("from outside only the forwarded SSH port reaches graphic"):
        outside.wait_until_succeeds("timeout 5 bash -c \"exec 3<>/dev/tcp/192.168.1.1/22\"", timeout=60)
        outside.fail("timeout 5 bash -c \"exec 3<>/dev/tcp/192.168.1.1/18800\"")
        outside.fail("ping -c1 -W2 192.168.100.2")
        # The SSH server answering is graphic's (dao), not the root's.
        outside.succeed(
            "ssh -i /etc/deploy-key -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
            " dao@192.168.1.1 hostname | grep -qx graphic"
        )

    with subtest("other domains have no network path"):
        for d in ["audio", "peripheral"]:
            machine.fail(run(d, "ping -c1 -W2 192.168.1.2"))
            machine.fail(run(d, "ping -c1 -W2 192.168.100.1"))

    with subtest("domain-switch: graphic admins build and activate the system"):
        as_dao = "runuser -u dao --"
        as_nobody = "setpriv --reuid=nobody --regid=nogroup --clear-groups --"
        audio_v2 = "${nodes.machine.specialisation.audio-v2.configuration.system.build.toplevel}"
        # dao edits the flake the root builds, through the shared checkout.
        machine.wait_for_unit("nixos-config-seed.service")
        machine.succeed(run("graphic", f"{as_dao} touch /home/dao/nixos-config/.edited-by-dao"))
        machine.succeed("test -e /etc/nixos/.edited-by-dao && rm /etc/nixos/.edited-by-dao")
        # build: the root evaluates the flake (offline here) to exactly the
        # system built outside the VM.
        out = machine.succeed(run("graphic", f"{as_dao} domain-switch build"))
        assert out.strip() == "${qemuToplevel}", repr(out)
        # dry-activate a prebuilt system: only audio and graphic changed.
        out = machine.succeed(run("graphic", f"{as_dao} domain-switch dry-activate {audio_v2} 2>&1"))
        assert "container@audio.service" in out, out
        machine.succeed("journalctl --no-pager -b -t domain-switch | grep -q \"dry-activate /nix/store/.*-525288): \\|-525288): dry-activate\"" )
        # Refusals: not a system path, unknown action, not an admin.
        for args in ["switch /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-hello", "reboot", "test /etc/passwd"]:
            machine.fail(run("graphic", f"{as_dao} domain-switch {args}"))
        machine.fail(run("graphic", "domain-switch build"))
        machine.fail(run("graphic", f"{as_nobody} domain-switch build"))
        for d in ["audio", "network", "peripheral"]:
            machine.fail(run(d, "test -e /run/domain-switch"))

    with subtest("nix-daemon: only graphic's dao, other domains are refused"):
        machine.succeed(run("graphic", f"{as_dao} nix-store --store daemon -q --hash /run/current-system"))
        # Refused connections are closed by the daemon, which logs why.
        # (machined names domain users vu-<domain>-<uid> on the root.)
        for d in ["audio", "network", "peripheral", "graphic"]:
            machine.fail(run(d, "nix-store --store daemon -q --hash /run/current-system"))
            machine.succeed(f"journalctl --no-pager -b -u nix-daemon | grep -q \"user .vu-{d}-0. is not allowed to connect\"")

    # Changes system state, so it runs last.
    with subtest("deploy: switching the root VM restarts only changed domains"):
        target = "${nodes.machine.specialisation.audio-v2.configuration.system.build.toplevel}"
        domains = ["graphic", "audio", "network", "peripheral"]
        def invocations():
            return {
                d: machine.succeed(f"systemctl show -p InvocationID --value container@{d}.service").strip()
                for d in domains
            }
        before = invocations()
        deploy_cmd = "deploy --host 192.168.1.1 --port 22 --key /etc/deploy-key"
        def deploy(args):
            # Bounded, and with output in a file: a lingering child holding
            # the driver's pipe must not hang the test.
            return (f"timeout 300 {deploy_cmd} {args} > /tmp/deploy.log 2>&1 < /dev/null;"
                    " rc=$?; cat /tmp/deploy.log; exit $rc")

        # Preview: only the audio domain would restart; graphic changed but is
        # listed as not restarted; nothing changes yet.
        out = outside.succeed(deploy(f"--action dry-activate {target}"))
        # switch-to-configuration reports a container restart as stop + start
        # and a skipped one as "would NOT stop the following changed units".
        lines = out.splitlines()
        acting = [l for l in lines if any(f"would {v} " in l for v in ("stop", "start", "restart"))]
        skipped = [l for l in lines if "would NOT" in l]
        assert any("container@audio.service" in l for l in acting), out
        assert any("container@graphic.service" in l for l in skipped), out
        for d in ["graphic", "network", "peripheral"]:
            assert not any(f"container@{d}.service" in l for l in acting), out
        assert invocations() == before
        machine.fail(run("audio", "test -e /etc/domain-generation"))

        # Switch: copy, set the system profile, activate.
        outside.succeed(deploy(target))
        machine.succeed(f"test $(readlink -f /run/current-system) = {target}")
        machine.succeed(f"test $(readlink -f /nix/var/nix/profiles/system) = {target}")
        machine.wait_for_unit("container@audio.service")
        machine.wait_until_succeeds(run("audio", "grep -qx audio-v2 /etc/domain-generation"), timeout=60)
        after = invocations()
        assert after["audio"] != before["audio"], "audio domain was not restarted"
        for d in ["graphic", "network", "peripheral"]:
            assert after[d] == before[d], f"{d} domain restarted by the switch"
        # Graphic's change applies only when it is restarted explicitly.
        machine.fail(run("graphic", "test -e /etc/domain-generation"))
        machine.succeed("systemctl restart container@graphic.service")
        machine.wait_until_succeeds(run("graphic", "grep -qx graphic-v2 /etc/domain-generation"), timeout=60)
        machine.wait_until_succeeds("systemctl -M graphic is-active graphic-session", timeout=60)

        # The system still works after the switch: graphic can play audio.
        machine.wait_until_succeeds(
            run("graphic", "runuser -u dao -- timeout 10 pactl -s unix:/run/domain-pipewire/pulse/native list short sinks | grep -q alsa_output"),
            timeout=90,
        )

        # Without the key, nothing can be deployed.
        outside.fail("ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null dao@192.168.1.1 true")

    # Reboots the root VM, so it runs last.
    with subtest("self-deploy: editable flake on a persistent disk, evaluated offline in the VM"):
        attr = "/etc/nixos#nixosConfigurations.qemu-${pkgs.stdenv.hostPlatform.system}.config.system.build.toplevel"
        machine.wait_for_unit("nixos-config-seed.service")
        machine.succeed("findmnt -n -o SOURCE /var/lib/nixos-config | grep -q ^/dev/vd")
        machine.succeed("test -w /etc/nixos/flake.nix && test -f /etc/nixos/flake.lock")
        machine.fail("test -e /etc/nixos/lost+found")

        # Unedited, it evaluates offline to exactly the system built outside
        # the VM, so `nixos-rebuild switch` without edits is a no-op.
        out = machine.succeed(f"nix build --offline --no-link --print-out-paths '{attr}'").strip()
        assert out == "${qemuToplevel}", f"in-VM evaluation differs: {out}"

        # Edit the audio domain: the build plan now rebuilds that domain.
        machine.succeed(
            "sed -i 's|^  networking.hostName = \"audio\";|&\\n  environment.etc.\"self-deployed\".text = \"yes\";|' /etc/nixos/hosts/qemu/domains/audio.nix"
        )
        machine.succeed("grep -q self-deployed /etc/nixos/hosts/qemu/domains/audio.nix")
        plan = machine.succeed(f"nix build --offline --dry-run '{attr}' 2>&1")
        assert "nixos-system-audio" in plan, plan
        for d in ["graphic", "network", "peripheral"]:
            assert f"nixos-system-{d}" not in plan, plan

        # The edit survives a reboot, and the disk is not re-seeded.
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.succeed("grep -q self-deployed /etc/nixos/hosts/qemu/domains/audio.nix")
        machine.succeed("systemctl show -p ConditionResult --value nixos-config-seed.service | grep -qx no")
  '';
}
