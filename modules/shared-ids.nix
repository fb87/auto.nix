# Numeric IDs that must agree across domains. The containers share the
# host's user namespace, so file ownership on shared bind mounts is only
# meaningful if every domain maps these names to the same numbers.
{
  # Members may connect to the audio domain's shared PipeWire/Pulse sockets.
  audioClientsGid = 2001;
}
