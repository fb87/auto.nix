# Client side of the root's framed brokers (modules/auto-nix/lib/broker.nix).
#   broker-call <socket> <request>
# Sends the request line, then stdin (unless it is a terminal); writes the
# remote stdout and stderr to stdout and stderr; exits with the remote exit
# status, or 255 if the reply ends without one.
{ writeShellApplication, socat, coreutils }:

writeShellApplication {
  name = "broker-call";
  runtimeInputs = [ socat coreutils ];
  text = ''
    [ $# -eq 2 ] || { echo "usage: broker-call <socket> <request>" >&2; exit 2; }
    sock=$1
    req=$2
    case "$req" in *$'\n'*) echo "broker-call: request must be a single line" >&2; exit 2 ;; esac
    # After stdin ends, wait for the remote side to finish instead of
    # socat's 0.5s default. `read` takes one byte at a time from a pipe and
    # dd with bs=<len> never reads more than <len>, so nothing is consumed
    # past a frame.
    #
    # The request and stdin are fed through a FIFO by a background writer:
    # when the reply is complete the writer is killed, so an stdin that
    # never ends (e.g. a non-interactive ssh session) cannot keep this
    # client waiting.
    tmp=$(mktemp -d)
    feeder=
    trap '[ -z "$feeder" ] || kill "$feeder" 2>/dev/null || true; rm -rf "$tmp"' EXIT
    mkfifo "$tmp/in"
    if [ -t 0 ]; then
      printf '%s\n' "$req" > "$tmp/in" &
    else
      # Background jobs get /dev/null as stdin unless redirected
      # explicitly, so hand the real stdin over on fd 3.
      exec 3<&0
      { printf '%s\n' "$req"; exec cat <&3; } > "$tmp/in" &
      exec 3<&-
    fi
    feeder=$!
    rc=0
    socat -t 86400 - "UNIX-CONNECT:$sock" < "$tmp/in" \
      | (
          status=255
          type=
          while IFS=' ' read -r type len; do
            case "$len" in ""|*[!0-9]*) break ;; esac
            case "$type" in
              o) dd bs="$len" count=1 iflag=fullblock status=none ;;
              e) dd bs="$len" count=1 iflag=fullblock status=none >&2 ;;
              x) status=$((10#$len)); break ;;
              *) break ;;
            esac
          done
          if [ "$status" -eq 255 ] && [ "$type" != x ]; then
            echo "broker-call: connection to $sock failed or ended without an exit status" >&2
          fi
          exit "$status"
        ) || rc=$?
    exit "$rc"
  '';
}
