{ config, pkgs, lib, ... }:

{
  system.stateVersion = "26.11";
  networking.hostName = "peripheral";
  networking.useHostResolvConf = lib.mkForce true;
  services.udev.packages = [ pkgs.yubikey-personalization ];
  environment.systemPackages = with pkgs; [ usbutils libusb1 udev ];
}
