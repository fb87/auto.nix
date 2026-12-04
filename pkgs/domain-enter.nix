# Client for the root's domain-enter broker (modules/auto-nix/domain-enter.nix).
#   domain-enter <target>                 interactive root shell
#   domain-enter <target> -- <command>    run one command (via sh -lc);
#                                         stdin, stdout and stderr pass
#                                         through separately and the
#                                         command's exit status is returned
{ writeShellApplication, socat, coreutils }:

writeShellApplication {
  name = "domain-enter";
  runtimeInputs = [ socat coreutils ];
  text = ''
    dir=/run/domain-enter
    usage() {
      echo "usage: domain-enter <target> [-- <command>]" >&2
      targets=""
      for s in "$dir"/*; do
        case "$s" in *.run) continue ;; esac
        [ -S "$s" ] && targets="$targets ''${s##*/}"
      done
      echo "targets:''${targets:- (none accessible)}" >&2
      exit 2
    }
    [ $# -ge 1 ] || usage
    target=$1; shift
    case "$target" in ""|*/*|.*|*.run) usage ;; esac

    if [ $# -eq 0 ]; then
      sock="$dir/$target"
      [ -S "$sock" ] || { echo "domain-enter: no such target or no access: $target" >&2; usage; }
      [ -t 0 ] || { echo "domain-enter: interactive mode needs a terminal; use: domain-enter $target -- <command>" >&2; exit 2; }
      exec socat "FILE:$(tty),raw,echo=0" "UNIX-CONNECT:$sock"
    fi

    [ "$1" = "--" ] || usage
    shift
    [ $# -ge 1 ] || usage
    cmd="$*"
    case "$cmd" in *$'\n'*) echo "domain-enter: command must be a single line" >&2; exit 2 ;; esac
    sock="$dir/$target.run"
    [ -S "$sock" ] || { echo "domain-enter: no such target or no access: $target" >&2; usage; }
    # First line is the command, the rest is its stdin. After stdin ends,
    # wait for the remote side to finish instead of socat's 0.5s default.
    # The reply is framed (see the broker in modules/auto-nix/domain-enter.nix):
    # "o|e <len>" headers each followed by exactly <len> bytes for stdout
    # or stderr, then "x <status>". `read` takes one byte at a time from a
    # pipe and dd with bs=<len> never reads more than <len>, so nothing is
    # consumed past a frame.
    rc=0
    { printf '%s\n' "$cmd"; [ -t 0 ] || cat; } \
      | socat -t 86400 - "UNIX-CONNECT:$sock" \
      | (
          status=255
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
            echo "domain-enter: connection to $target failed or ended without an exit status" >&2
          fi
          exit "$status"
        ) || rc=$?
    exit "$rc"
  '';
}
