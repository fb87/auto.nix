{ lib, ... }:

# Routing, NAT, forwarding policy and DNS for the segments come from
# autoNix.network (hosts/qemu/domains.nix). Here: how the uplink gets its
# address. In the VM that is QEMU's user network on eth0, by DHCP.
{
  system.stateVersion = "26.11";
  networking.hostName = "network";
  networking.interfaces.eth0.useDHCP = true;
  services.openssh.enable = false;
}
