# Client for the root's domain-enter broker (modules/auto-nix/domain-enter.nix).
#   domain-enter <target>                 interactive root shell
#   domain-enter <target> -- <command>    run one command (via sh -lc);
#                                         stdin, stdout and stderr pass
#                                         through separately and the
#                                         command's exit status is returned
{ writeShellApplication, socat, coreutils, broker-call }:

writeShellApplication {
  name = "domain-enter";
  runtimeInputs = [ socat coreutils broker-call ];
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
    sock="$dir/$target.run"
    [ -S "$sock" ] || { echo "domain-enter: no such target or no access: $target" >&2; usage; }
    # stdin, stdout, stderr and the exit status pass through the broker.
    exec broker-call "$sock" "$*"
  '';
}
