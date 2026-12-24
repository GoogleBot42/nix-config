{ config, lib, ... }:

# Gitea Actions runners for git.neet.dev.
# To enable, assign a machine the 'gitea-actions-runner' system role.

{
  imports = [
    ./gitea-actions-runner-podman.nix
  ];

  config = lib.mkIf (config.thisMachine.hasRole."gitea-actions-runner" && !config.boot.isContainer) {
    age.secrets.gitea-actions-runner-token.file = "${config.inputs.secrets}/gitea-actions-runner-token.age";
  };
}
