{ lib, ... }:

# PipeWire itself is configured by autoNix.audioSharing (this is its server).
{
  system.stateVersion = "26.11";
  networking.hostName = "audio";
  networking.useHostResolvConf = lib.mkForce true;
}
