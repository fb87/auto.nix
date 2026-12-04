# Numeric IDs shared between the root VM and the domains.
#
# Every domain runs in its own user namespace: container uid/gid N is host
# uid/gid `userns.<domain> + N`. Root inside a domain is therefore an
# unprivileged host user, and anything shared across domains (bind-mounted
# sockets, device nodes) must be granted to the mapped host IDs explicitly.
rec {
  userns = {
    graphic = 524288; # 0x80000
    audio = 589824; # 0x90000
    network = 655360; # 0xA0000
    peripheral = 720896; # 0xB0000
  };

  # Host ID of container ID `id` in `domain`.
  hostId = domain: id: userns.${domain} + id;

  # Group inside the graphic domain allowed to use the audio domain's
  # shared PipeWire/Pulse sockets.
  audioClientsGid = 2001;

  # Group inside the graphic domain allowed to use domain-enter, i.e. to
  # get a root shell in the audio, network and peripheral domains.
  domainAdminsGid = 2002;

  # NixOS' fixed pipewire uid/gid (config.ids.{uids,gids}.pipewire).
  pipewireId = 323;
}
