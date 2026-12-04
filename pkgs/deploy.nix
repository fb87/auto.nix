# Push a root VM configuration over SSH and activate it.
#
#   deploy [options] [TOPLEVEL]
#
# Without TOPLEVEL, builds .#nixosConfigurations.qemu-<system> from --flake.
# The root VM owns every domain, so activating its configuration also
# applies domain changes: containers whose configuration changed restart,
# the others keep running. `--action dry-activate` shows what would restart.
{ writeShellApplication, openssh, nix, coreutils }:

writeShellApplication {
  name = "deploy";
  runtimeInputs = [ openssh nix coreutils ];
  text = ''
    # Do not depend on the caller's nix.conf enabling these.
    nix() { command nix --extra-experimental-features "nix-command flakes" "$@"; }

    host=127.0.0.1
    port=2222
    key=.secrets/qemu-root
    action=switch
    flake=.
    system=""
    toplevel=""

    usage() {
      cat >&2 <<USAGE
    usage: deploy [--host HOST] [--port PORT] [--key FILE] [--flake DIR]
                  [--system SYSTEM] [--action switch|test|boot|dry-activate]
                  [TOPLEVEL]
    defaults: --host $host --port $port --key $key --flake $flake
              --system <this machine's system> --action $action
    USAGE
      exit 2
    }

    while [ $# -gt 0 ]; do
      case "$1" in
        --host) host=$2; shift 2 ;;
        --port) port=$2; shift 2 ;;
        --key) key=$2; shift 2 ;;
        --flake) flake=$2; shift 2 ;;
        --system) system=$2; shift 2 ;;
        --action) action=$2; shift 2 ;;
        -h|--help) usage ;;
        -*) echo "deploy: unknown option $1" >&2; usage ;;
        *) [ -z "$toplevel" ] || usage; toplevel=$1; shift ;;
      esac
    done
    case "$action" in switch|test|boot|dry-activate) ;; *) usage ;; esac
    [ -r "$key" ] || { echo "deploy: SSH key not readable: $key" >&2; exit 2; }

    if [ -z "$toplevel" ]; then
      [ -n "$system" ] || system=$(nix eval --raw --impure --expr builtins.currentSystem)
      attr="$flake#nixosConfigurations.qemu-$system.config.system.build.toplevel"
      echo "deploy: building $attr" >&2
      toplevel=$(nix build --no-link --print-out-paths "$attr")
    fi

    # The VM regenerates its host key on every boot (tmpfs root), so it
    # cannot be pinned; the connection is authenticated by our key only.
    ssh_opts=(-p "$port" -i "$key" -o IdentitiesOnly=yes -o BatchMode=yes
              -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no
              -o LogLevel=ERROR)
    export NIX_SSHOPTS="''${ssh_opts[*]}"

    echo "deploy: copying $toplevel to root@$host" >&2
    nix copy --to "ssh-ng://root@$host" "$toplevel"

    remote="set -e"
    case "$action" in
      switch|boot) remote="$remote; nix-env -p /nix/var/nix/profiles/system --set $toplevel" ;;
    esac
    remote="$remote; $toplevel/bin/switch-to-configuration $action"

    echo "deploy: $action on root@$host" >&2
    exec ssh "''${ssh_opts[@]}" "root@$host" "$remote"
  '';
}
