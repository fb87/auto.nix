{
  description = "NixOS mixed-criticality multi-domain QEMU prototype";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs = { self, nixpkgs }:
    let
      system = "aarch64-linux";
      lib = nixpkgs.lib;
    in {
      nixosConfigurations.qemu = lib.nixosSystem {
        inherit system;
        modules = [
          ./hosts/qemu/configuration.nix
          ./modules/domains.nix
        ];
      };

      apps.${system}.runvm = {
        type = "app";
        program = "${self.nixosConfigurations.qemu.config.system.build.vm}/bin/run-root-qemu-vm";
      };

      packages.${system}.runvm = self.nixosConfigurations.qemu.config.system.build.vm;

    };
}
