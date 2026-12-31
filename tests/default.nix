# Central flake check wiring. Keep test registration here so flake.nix only
# imports the test abstraction instead of growing per-test plumbing.
{ inputs, self }:
let
  inherit (inputs) nixpkgs;

  # deploy-rs exposes checks for every supported system; keep only the Linux
  # deploy checks so the flake check set matches the NixOS hosts we actually deploy.
  linuxDeployLibs = nixpkgs.lib.filterAttrs
    (system: _: nixpkgs.lib.hasSuffix "-linux" system)
    inputs.deploy-rs.lib;

  bootTestSystem = "x86_64-linux";

  unitChecksFor = system:
    let
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      pia-vpn-port-refresh = import ./pia-vpn-port-refresh-check.nix { inherit pkgs; };
    }
    // nixpkgs.lib.optionalAttrs (system == bootTestSystem) {
      initrd-tailscale-unlock = import ./initrd-tailscale-unlock.nix { inherit pkgs; };
      # s0's own package set: the jobs use packages from this repo's overlay.
      subtitles = import ./subtitles.nix { inherit (self.nixosConfigurations.s0) pkgs; };
      # kif's own package set: pgs comes from this repo's overlay.
      pgs-confinement = import ./pgs-confinement.nix { inherit (self.nixosConfigurations.kif) pkgs; };
      pgs-uploads = import ./pgs-uploads.nix { inherit (self.nixosConfigurations.kif) pkgs; };
      pgs-public-site = import ./pgs-public-site.nix { inherit (self.nixosConfigurations.kif) pkgs; };
      kiln-relay = import ./kiln-relay.nix { inherit (self.nixosConfigurations.kif) pkgs; };
      tang-unlock = import ./tang-unlock.nix { inherit pkgs; };
      ups-outage = import ./ups-outage.nix { inherit pkgs; };
    }
    # Boot every machine in a QEMU guest. All of them are registered for the
    # CI runner's system; a machine of another architecture is emulated.
    // nixpkgs.lib.optionalAttrs (system == bootTestSystem)
      (nixpkgs.lib.mapAttrs'
        (hostname: nixosConfiguration: nixpkgs.lib.nameValuePair "boot-${hostname}"
          (import ./boot.nix {
            inherit hostname nixosConfiguration;
            inherit (self) lib;
            hostPkgs = pkgs;
            nixosLib = import (nixosConfiguration.pkgs.path + "/nixos/lib") { inherit (self) lib; };
          }))
        self.nixosConfigurations)
    // {
      # Sandboxed-workspace guest systems are only referenced through their
      # image tarballs, so their store paths never appear in any host closure.
      # Root them here so CI builds them explicitly and pushes their closures
      # to the binary cache (see .gitea/scripts/build-and-cache.sh).
      workspace-guests = pkgs.linkFarm "workspace-guests"
        (nixpkgs.lib.concatLists (nixpkgs.lib.mapAttrsToList
          (host: cfg: nixpkgs.lib.optional
            (cfg.pkgs.stdenv.hostPlatform.system == system
            && cfg.config.system.build ? sandboxedWorkspaceGuests)
            { name = host; path = cfg.config.system.build.sandboxedWorkspaceGuests; })
          self.nixosConfigurations));
    };
in
builtins.mapAttrs
  (system: deployLib:
  (deployLib.deployChecks self.deploy) // unitChecksFor system)
  linuxDeployLibs
