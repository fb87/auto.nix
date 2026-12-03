{
  description = "Minimal NixOS root partition with an isolated QEMU QM container";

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
          ./modules/qm-container.nix
          ./modules/qm-graphics.nix
        ];
      };

      apps.${system}.runvm = {
        type = "app";
        program = "${self.nixosConfigurations.qemu.config.system.build.vm}/bin/run-root-qemu-vm";
      };

      packages.${system}.runvm = self.nixosConfigurations.qemu.config.system.build.vm;
    };
}
