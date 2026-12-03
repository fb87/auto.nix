{ config, pkgs, lib, ... }:

{
  system.stateVersion = "26.11";
  networking.hostName = "network";
  networking.useDHCP = lib.mkForce true;
  boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
  networking.firewall = {
    enable = true;
    allowedTCPPorts = [ 22 ];
    extraCommands = ''
      iptables -A FORWARD -i eth0 -o uplink -j ACCEPT
      iptables -A FORWARD -i uplink -o eth0 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
      iptables -t nat -A POSTROUTING -s 192.168.100.0/24 -o uplink -j MASQUERADE
    '';
    extraStopCommands = ''
      iptables -D FORWARD -i eth0 -o uplink -j ACCEPT || true
      iptables -D FORWARD -i uplink -o eth0 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT || true
      iptables -t nat -D POSTROUTING -s 192.168.100.0/24 -o uplink -j MASQUERADE || true
    '';
  };
  services.openssh.enable = false;
  environment.systemPackages = with pkgs; [ iproute2 nftables bind ];
}
