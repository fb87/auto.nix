{ config, pkgs, lib, ... }:

# Network domain: the gateway for the graphic domain.
#   eth0         uplink to the root (10.10.0.2, root is 10.10.0.1)
#   lan-graphic  graphic segment on br-graphic (192.168.100.1/24)
# Forwarding policy and NAT for graphic live here; the root only sees
# traffic already masqueraded as 10.10.0.2.
{
  system.stateVersion = "26.11";
  networking.hostName = "network";
  networking.useHostResolvConf = lib.mkForce true;

  networking.nat = {
    enable = true;
    internalInterfaces = [ "lan-graphic" ];
    externalInterface = "eth0";
  };

  networking.firewall = {
    enable = true;
    # Own chain so firewall reloads stay idempotent.
    extraCommands = ''
      iptables -w -N domain-fwd 2>/dev/null || iptables -w -F domain-fwd
      iptables -w -D FORWARD -j domain-fwd 2>/dev/null || true
      iptables -w -I FORWARD -j domain-fwd
      iptables -w -A domain-fwd -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
      iptables -w -A domain-fwd -i lan-graphic -d 10.10.0.1 -j DROP
      iptables -w -A domain-fwd -i lan-graphic -o eth0 -j ACCEPT
      iptables -w -A domain-fwd -j DROP
    '';
    extraStopCommands = ''
      iptables -w -D FORWARD -j domain-fwd 2>/dev/null || true
      iptables -w -F domain-fwd 2>/dev/null || true
      iptables -w -X domain-fwd 2>/dev/null || true
    '';
  };

  services.openssh.enable = false;
  environment.systemPackages = with pkgs; [ iproute2 iptables bind ];
}
