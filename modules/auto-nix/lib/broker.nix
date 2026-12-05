# Framed request/response brokers on the root, shared by domain-enter and
# domain-switch. A broker is a socket-activated service (Accept=yes) whose
# connection reads one request line, then runs a command with the rest of
# the connection as its stdin.
#
# Reply protocol (client: pkgs/broker-call.nix):
#   "o <len>\n" <len bytes>   chunk of the command's stdout
#   "e <len>\n" <len bytes>   chunk of the command's stderr
#   "x <status>\n"            exit status, last frame
# One framer per stream reads up to 64 KiB at a time; a lock keeps frames
# from the two framers from interleaving.
{ pkgs, lib }:

{
  # Server script for one broker. `run` is a shell snippet executed with the
  # request in "$req"; its stdout/stderr are framed back to the client.
  # `prepare` may adjust the FIFOs ("$tmp/out", "$tmp/err") before `run`.
  # The script's first argument is the connection's instance name (%i),
  # which carries the caller's pid and uid; it is logged with the request.
  # `label` prefixes the journal lines (default: `name`).
  mkServer = { name, tag, run, label ? name, prepare ? "", path ? [ ] }:
    pkgs.writeShellScript name ''
      set -u
      PATH=${lib.makeBinPath ([ pkgs.coreutils pkgs.util-linux ] ++ path)}
      conn=$1
      IFS= read -r req || exit 2
      logger -t ${tag} "${label} (connection $conn): $req"

      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT
      mkfifo -m 0600 "$tmp/out" "$tmp/err"
      : > "$tmp/lock"
      ${prepare}

      framer() { # $1: frame type; reads the stream on stdin
        exec 9< "$tmp/lock"
        while :; do
          dd bs=65536 count=1 status=none of="$tmp/chunk.$1"
          len=$(stat -c %s "$tmp/chunk.$1")
          [ "$len" -gt 0 ] || break
          flock 9
          printf '%s %d\n' "$1" "$len"
          cat "$tmp/chunk.$1"
          flock -u 9
        done
      }
      framer o < "$tmp/out" & out_pid=$!
      framer e < "$tmp/err" & err_pid=$!

      rc=0
      { ${run}
      } > "$tmp/out" 2> "$tmp/err" || rc=$?
      wait "$out_pid" "$err_pid"

      logger -t ${tag} "${label} (connection $conn): exit $rc"
      printf 'x %d\n' "$rc"
    '';

  # Socket and service units for one broker endpoint.
  mkUnits = { name, description, path, group, server, requires ? [ ] }: {
    socket = {
      inherit description;
      wantedBy = [ "sockets.target" ];
      listenStreams = [ path ];
      socketConfig = {
        Accept = true;
        MaxConnections = 4;
        SocketUser = "root";
        # A named host group: SocketGroup= resolves names.
        SocketGroup = group;
        SocketMode = "0660";
      };
    };
    service = {
      inherit description requires;
      after = requires;
      serviceConfig = {
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "socket";
        ExecStart = "${server} %i";
      };
    };
  };
}
