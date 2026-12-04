{
  description = "NixOS mixed-criticality multi-domain QEMU prototype";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    let
      systems = [ "aarch64-linux" "x86_64-linux" ];
      mkQemu = system: nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          ./hosts/qemu/configuration.nix
          ./modules/domains.nix
        ];
      };
      qemuConfigurations = builtins.listToAttrs (map (system: {
        name = "qemu-${system}";
        value = mkQemu system;
      }) systems);
    in
    {
      nixosConfigurations = qemuConfigurations // {
        qemu = qemuConfigurations."qemu-aarch64-linux";
      };
    }
    // flake-utils.lib.eachSystem systems (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        runvm = qemuConfigurations."qemu-${system}".config.system.build.vm;
        deploy = pkgs.callPackage ./pkgs/deploy.nix { };
      in {
        checks.multi-domain = import ./tests/qm.nix { inherit pkgs; };
        packages.runvm = runvm;
        packages.deploy = deploy;
        apps.deploy = {
          type = "app";
          program = "${deploy}/bin/deploy";
        };
        apps.runvm = {
          type = "app";
          program = "${runvm}/bin/run-root-qemu-vm";
        };
      });
}
