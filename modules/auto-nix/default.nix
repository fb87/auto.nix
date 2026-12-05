# auto.nix: mixed-criticality domains on NixOS (nixosModules.default).
#
# Generic machinery only; a host supplies its domains, devices and network
# topology (see hosts/qemu for the QEMU prototype).
{
  imports = [
    ./domains.nix
    ./audio-sharing.nix
    ./domain-enter.nix
    ./switch.nix
    ./network.nix
  ];
}
