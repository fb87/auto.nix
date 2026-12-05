# Network domain: owns the physical uplinks; the root has no network.
#
#   autoNix.network = {
#     enable = true;
#     domain = "network";
#     uplinks = [ "eth0" ];                    # moved into the domain
#     segments.graphic.prefix = "192.168.100"; # one /24 per client domain
#     allow = [ { from = "graphic"; to = "assistant"; ports = [ 18800 ]; } ];
#     forwards = [ { port = 22; to = "graphic"; } ];   # inbound on uplinks
#     dns.hosts."example.test" = "192.168.1.2";
#   };
#
# Each segment is an L2 bridge br-<domain> on the root with no address on it:
# the network domain is <prefix>.1 (gateway and DNS), the client <prefix>.2.
# The network domain forwards by default-deny: segment -> uplinks, declared
# segment -> segment rules, and declared inbound port forwards (DNAT). It
# masquerades towards the uplinks and runs dnsmasq for the segments. How the
# uplinks get their addresses (DHCP, static, NetworkManager) is up to the
# host, in autoNix.domains.<domain>.config.
{ config, lib, ... }:

let
  inherit (lib) mkOption types;
  cfg = config.autoNix.network;
  segNames = lib.attrNames cfg.segments;
  lan = seg: "lan-${seg}";
  gw = seg: "${cfg.segments.${seg}.prefix}.1";
  client = seg: "${cfg.segments.${seg}.prefix}.2";

  rules = lib.concatStringsSep "\n";
  dport = f: toString (if f.toPort == null then f.port else f.toPort);
  ports = ps: lib.concatMapStringsSep "," toString ps;

  firewall = ''
    # Forwarding: default deny.
    iptables -w -N domain-fwd 2>/dev/null || iptables -w -F domain-fwd
    iptables -w -D FORWARD -j domain-fwd 2>/dev/null || true
    iptables -w -I FORWARD -j domain-fwd
    iptables -w -A domain-fwd -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    ${rules (lib.concatMap (seg: map (up:
      "iptables -w -A domain-fwd -i ${lan seg} -o ${up} -j ACCEPT") cfg.uplinks) segNames)}
    ${rules (map (a:
      "iptables -w -A domain-fwd -i ${lan a.from} -o ${lan a.to} -d ${client a.to} -p ${a.proto} -m multiport --dports ${ports a.ports} -j ACCEPT")
      cfg.allow)}
    ${rules (lib.concatMap (f: map (up:
      "iptables -w -A domain-fwd -i ${up} -o ${lan f.to} -d ${client f.to} -p ${f.proto} --dport ${dport f} -j ACCEPT")
      cfg.uplinks) cfg.forwards)}
    iptables -w -A domain-fwd -j DROP

    # NAT: masquerade towards the uplinks, DNAT the inbound forwards.
    iptables -w -t nat -N domain-post 2>/dev/null || iptables -w -t nat -F domain-post
    iptables -w -t nat -D POSTROUTING -j domain-post 2>/dev/null || true
    iptables -w -t nat -I POSTROUTING -j domain-post
    ${rules (map (up: "iptables -w -t nat -A domain-post -o ${up} -j MASQUERADE") cfg.uplinks)}
    iptables -w -t nat -N domain-pre 2>/dev/null || iptables -w -t nat -F domain-pre
    iptables -w -t nat -D PREROUTING -j domain-pre 2>/dev/null || true
    iptables -w -t nat -I PREROUTING -j domain-pre
    ${rules (lib.concatMap (f: map (up:
      "iptables -w -t nat -A domain-pre -i ${up} -p ${f.proto} --dport ${toString f.port} -j DNAT --to-destination ${client f.to}:${dport f}")
      cfg.uplinks) cfg.forwards)}
  '';
  firewallStop = ''
    iptables -w -D FORWARD -j domain-fwd 2>/dev/null || true
    iptables -w -F domain-fwd 2>/dev/null || true
    iptables -w -X domain-fwd 2>/dev/null || true
    for c in domain-post:POSTROUTING domain-pre:PREROUTING; do
      iptables -w -t nat -D "''${c#*:}" -j "''${c%:*}" 2>/dev/null || true
      iptables -w -t nat -F "''${c%:*}" 2>/dev/null || true
      iptables -w -t nat -X "''${c%:*}" 2>/dev/null || true
    done
  '';

  ruleType = types.submodule {
    options = {
      from = mkOption { type = types.str; description = "Source segment (domain)."; };
      to = mkOption { type = types.str; description = "Destination segment (domain)."; };
      proto = mkOption { type = types.enum [ "tcp" "udp" ]; default = "tcp"; };
      ports = mkOption { type = types.listOf types.port; description = "Destination ports."; };
    };
  };
  forwardType = types.submodule {
    options = {
      to = mkOption { type = types.str; description = "Segment (domain) receiving the connection."; };
      proto = mkOption { type = types.enum [ "tcp" "udp" ]; default = "tcp"; };
      port = mkOption { type = types.port; description = "Port on the uplinks."; };
      toPort = mkOption { type = types.nullOr types.port; default = null; description = "Port in the domain (default: same)."; };
    };
  };
in
{
  options.autoNix.network = {
    enable = lib.mkEnableOption "a network domain owning the uplinks (the root gets no network)";
    domain = mkOption {
      type = types.str;
      default = "network";
      description = "Domain owning the uplinks.";
    };
    uplinks = mkOption {
      type = types.listOf types.str;
      description = "Physical interfaces moved into the network domain.";
    };
    segments = mkOption {
      type = types.attrsOf (types.submodule {
        options.prefix = mkOption {
          type = types.strMatching "[0-9]+\\.[0-9]+\\.[0-9]+";
          description = "First three octets of the segment's /24.";
        };
      });
      default = { };
      description = "Client domains, one segment each.";
    };
    allow = mkOption {
      type = types.listOf ruleType;
      default = [ ];
      description = "Allowed connections between segments.";
    };
    forwards = mkOption {
      type = types.listOf forwardType;
      default = [ ];
      description = "Inbound port forwards from the uplinks into segments.";
    };
    dns.hosts = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = "Extra name -> address entries served to the segments.";
    };
  };

  config = lib.mkIf cfg.enable {
    # The root: no addresses, no DHCP; only address-less segment bridges.
    networking.useDHCP = false;
    networking.bridges = lib.listToAttrs (map (seg:
      lib.nameValuePair "br-${seg}" { interfaces = [ ]; }) segNames);
    boot.kernel.sysctl = lib.listToAttrs (lib.concatMap (seg: [
      (lib.nameValuePair "net.ipv6.conf.br-${seg}.disable_ipv6" 1)
      (lib.nameValuePair "net.ipv6.conf.${lan seg}.disable_ipv6" 1)
      (lib.nameValuePair "net.ipv6.conf.vb-${seg}.disable_ipv6" 1)
    ]) segNames);

    autoNix.domains = {
      ${cfg.domain} = {
        network = {
          privateNetwork = true;
          interfaces = cfg.uplinks;
          extraVeths = lib.listToAttrs (map (seg: lib.nameValuePair (lan seg) {
            hostBridge = "br-${seg}";
            localAddress = "${gw seg}/24";
          }) segNames);
        };
        config = { lib, ... }: {
          networking.useHostResolvConf = lib.mkForce false;
          boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
          networking.firewall = {
            enable = true;
            extraCommands = firewall;
            extraStopCommands = firewallStop;
            # DNS for the segments.
            interfaces = lib.listToAttrs (map (seg: lib.nameValuePair (lan seg) {
              allowedUDPPorts = [ 53 ];
              allowedTCPPorts = [ 53 ];
            }) segNames);
          };
          services.dnsmasq = {
            enable = true;
            resolveLocalQueries = false;
            settings = {
              interface = map lan segNames;
              bind-dynamic = true;
              no-hosts = true;
              address = lib.mapAttrsToList (n: a: "/${n}/${a}") cfg.dns.hosts;
            };
          };
        };
      };
    } // lib.listToAttrs (map (seg: lib.nameValuePair seg {
      network = {
        privateNetwork = true;
        hostBridge = "br-${seg}";
        localAddress = "${client seg}/24";
      };
      config = { lib, ... }: {
        networking.useHostResolvConf = lib.mkForce false;
        networking.defaultGateway = { address = gw seg; interface = "eth0"; };
        networking.nameservers = [ (gw seg) ];
      };
    }) segNames);

    assertions = [
      {
        assertion = !(lib.elem cfg.domain segNames);
        message = "autoNix.network.segments must not contain the network domain itself.";
      }
      {
        assertion = lib.all (r: lib.elem r.from segNames && lib.elem r.to segNames) cfg.allow
          && lib.all (f: lib.elem f.to segNames) cfg.forwards;
        message = "autoNix.network.allow/forwards may only name segments.";
      }
    ];
  };
}
