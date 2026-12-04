{
  description = "NixOS mixed-criticality multi-domain QEMU prototype";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    let
      systems = [ "aarch64-linux" "x86_64-linux" ];
      # Seeded into the root VM's editable /etc/nixos (hosts/qemu/self-deploy.nix),
      # with every locked input so it evaluates offline in the VM.
      selfDeploy = {
        autoNix.selfDeploy = {
          source = self.outPath;
          inputs = [ nixpkgs.outPath flake-utils.outPath flake-utils.inputs.systems.outPath ];
        };
      };
      mkQemu = system: nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          ./hosts/qemu/configuration.nix
          selfDeploy
        ];
      };
      qemuConfigurations = builtins.listToAttrs (map (system: {
        name = "qemu-${system}";
        value = mkQemu system;
      }) systems);
    in
    {
      # Generic domain machinery for other hosts (see modules/auto-nix).
      nixosModules.default = ./modules/auto-nix;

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
        checks.multi-domain = import ./tests/qm.nix {
          inherit pkgs selfDeploy;
          # The plain configuration the in-VM self-deploy test evaluates to.
          qemuToplevel = qemuConfigurations."qemu-${system}".config.system.build.toplevel;
        };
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
