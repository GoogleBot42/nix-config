{ config, lib, pkgs, ... }:

# Podman-backed Gitea Actions runner.
#
# This is intentionally separate from the legacy NixOS-container runner. New or
# migrated workflows opt in with `runs-on: nixos-podman`, while existing
# `runs-on: nixos` jobs remain on the legacy runner until deliberately changed.

let
  thisMachineIsARunner = config.thisMachine.hasRole."gitea-actions-runner";
  podmanRunnerInstance = "podman";
  podmanRunnerName = "gitea-runner-podman";
  ubuntuRunnerInstance = "ubuntu";
  ubuntuRunnerName = "gitea-runner-ubuntu";
  runnerImageName = "localhost/gitea-runner-nix";
  runnerImageTag = "latest";

  # Podman job containers share the host kernel's binfmt_misc registrations.
  # With preferStaticEmulators (set below) registrations use the fix-binary
  # flag, so the kernel pins the interpreter at registration time and nothing
  # needs to exist inside the container rootfs. For any registration that has
  # no static emulator (interpreterSandboxPath != null), fall back to baking
  # its interpreter root into the runner image.
  binfmtInterpreterRoots = lib.unique (
    lib.filter (path: path != null) (
      map (registration: registration.interpreterSandboxPath) (
        lib.attrValues config.boot.binfmt.registrations
      )
    )
  );

  # Nix settings for jobs. act parses the image's Env as dotenv lines, so a
  # multi-line NIX_CONFIG breaks every image variable; ship a nix.conf instead.
  # The host substituters are repeated here because the job container has
  # its own /etc; the host store itself is visible through the /nix overlay.
  runnerNixConf = pkgs.writeTextDir "etc/nix/nix.conf" (''
    experimental-features = nix-command flakes
    sandbox = false
    substituters = ${toString config.nix.settings.substituters}
    trusted-public-keys = ${toString config.nix.settings.trusted-public-keys}
  '' + lib.optionalString (config.boot.binfmt.emulatedSystems != [ ]) ''
    extra-platforms = ${toString config.boot.binfmt.emulatedSystems}
  '');

  runnerImage = pkgs.dockerTools.buildImageWithNixDb {
    name = runnerImageName;
    tag = runnerImageTag;
    copyToRoot = pkgs.buildEnv {
      name = "gitea-runner-image-root";
      pathsToLink = [ "/bin" "/etc" ];
      paths = (with pkgs; [
        attic-client
        bashInteractive
        cacert
        coreutils
        curl
        findutils
        gawk
        git
        gnugrep
        gnused
        gnutar
        gzip
        jq
        nix
        nodejs
        openssh
        xz
        zstd
      ]) ++ [ runnerNixConf ] ++ binfmtInterpreterRoots;
    };
    # Go, git and nix all derive their state directories from HOME, which act
    # does not set for job containers.
    extraCommands = "mkdir -m 0700 -p root";
    config = {
      Env = [
        "PATH=/bin"
        "USER=root"
        "HOME=/root"
        "NIX_PAGER=cat"
        "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
        "NIX_SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
      ];
      Cmd = [ "${pkgs.bashInteractive}/bin/bash" ];
    };
  };
in
{
  config = lib.mkIf (thisMachineIsARunner && !config.boot.isContainer) {
    # Register binfmt emulators as static binaries with the fix-binary (F)
    # flag so job containers can exec foreign-arch binaries without the
    # interpreter existing in their rootfs.
    boot.binfmt.preferStaticEmulators = true;

    virtualisation.podman = {
      enable = true;
      dockerSocket.enable = true;
      autoPrune = {
        enable = true;
        flags = [ "--filter=until=168h" ];
      };
    };

    systemd.services.gitea-runner-load-podman-image = {
      description = "Load Gitea Actions Podman runner job image";
      after = [ "podman.socket" ];
      requires = [ "podman.socket" ];
      wantedBy = [ "multi-user.target" ];
      before = [ "gitea-runner-${podmanRunnerInstance}.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      path = [ config.virtualisation.podman.package ];
      script = ''
        set -euo pipefail
        podman load --input ${runnerImage}
        podman image exists ${runnerImageName}:${runnerImageTag}
      '';
    };

    services.gitea-actions-runner.instances.${podmanRunnerInstance} = {
      enable = true;
      name = podmanRunnerName;
      url = "https://git.neet.dev/";
      tokenFile = config.age.secrets.gitea-actions-runner-token.path;
      labels = [ "nixos-podman:docker://${runnerImageName}:${runnerImageTag}" ];
      settings = {
        # act_runner kills jobs at its own config timeout (default 3h)
        # regardless of the workflow's timeout-minutes; keep this at least
        # as large as the longest workflow timeout (check-flake: 360 min).
        runner.timeout = "6h";
        container = {
          force_pull = false;
          require_docker = true;
          docker_host = "unix:///run/podman/podman.sock";
          # Reuse the host Nix store as a read-only lowerdir with a private
          # per-container writable overlay. Mount all of /nix, not just
          # /nix/store, so the copied-up Nix DB remains consistent with the
          # visible store paths while writes still stay out of the host store.
          options = "--volume /nix:/nix:O";
          # act drops every bind that is not allow-listed here, silently apart
          # from a per-job log line, so the overlay above depends on this.
          valid_volumes = [ "/nix" ];
        };
      };
    };

    systemd.services."gitea-runner-${podmanRunnerInstance}" = {
      # The runner itself, not the job container, clones the actions a
      # workflow names with `uses:`, and it runs git to do so.
      path = [ pkgs.git ];
      requires = [
        "gitea-runner-load-podman-image.service"
        "podman.socket"
      ];
      after = [
        "gitea-runner-load-podman-image.service"
        "podman.socket"
      ];
    };

    # Plain ubuntu-latest runner so unmodified GitHub Actions workflows work.
    # Jobs run in the catthehacker images, which mirror the tooling of
    # GitHub-hosted ubuntu runners. Kept as a separate instance so the
    # nix-specific container options above (host /nix overlay) don't apply
    # to ubuntu jobs.
    services.gitea-actions-runner.instances.${ubuntuRunnerInstance} = {
      enable = true;
      name = ubuntuRunnerName;
      url = "https://git.neet.dev/";
      tokenFile = config.age.secrets.gitea-actions-runner-token.path;
      labels = [
        "ubuntu-latest:docker://ghcr.io/catthehacker/ubuntu:act-latest"
        "ubuntu-24.04:docker://ghcr.io/catthehacker/ubuntu:act-24.04"
        "ubuntu-22.04:docker://ghcr.io/catthehacker/ubuntu:act-22.04"
      ];
      settings.runner.timeout = "6h";
      settings.container = {
        # Only pull when the image is missing; images update via autoPrune
        # cycling out old layers rather than pulling on every job.
        force_pull = false;
        require_docker = true;
        docker_host = "unix:///run/podman/podman.sock";
      };
    };

    systemd.services."gitea-runner-${ubuntuRunnerInstance}" = {
      path = [ pkgs.git ];
      requires = [ "podman.socket" ];
      after = [ "podman.socket" ];
    };
  };
}
