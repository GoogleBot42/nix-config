{ config, lib, pkgs, ... }:

# Podman-backed Gitea Actions runners: `nixos-podman` for this repository's
# own workflows, and plain ubuntu labels for unmodified GitHub Actions ones.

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

  # Jobs are clients of the host's Nix daemon (see the container options
  # below), so the only setting that is theirs is which commands exist.
  runnerNixConf = pkgs.writeTextDir "etc/nix/nix.conf" ''
    experimental-features = nix-command flakes
  '';

  runnerImageRoot = pkgs.buildEnv {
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
    ]) ++ [
      runnerNixConf
      # OpenSSH resolves the process UID, not the USER environment variable.
      (pkgs.writeTextDir "etc/passwd" "root:x:0:0:root:/root:/bin/bash\n")
      (pkgs.writeTextDir "etc/group" "root:x:0:\n")
    ] ++ binfmtInterpreterRoots;
  };

  runnerImage = pkgs.dockerTools.buildImageWithNixDb {
    name = runnerImageName;
    tag = runnerImageTag;
    copyToRoot = runnerImageRoot;
    # Go, git and nix all derive their state directories from HOME, which act
    # does not set for job containers.
    extraCommands = "mkdir -m 0700 -p root";
    config = {
      Env = [
        "PATH=/bin"
        "USER=root"
        "HOME=/root"
        "NIX_PAGER=cat"
        "NIX_REMOTE=daemon"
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

    # Jobs reach the binary cache at this host's tailnet name, but from a
    # podman bridge, which the firewall does not trust the way it trusts
    # tailscale0.
    networking.firewall.interfaces."podman+".allowedTCPPorts =
      lib.mkIf config.services.atticd.enable
        [ (lib.toInt (lib.last (lib.splitString ":" config.services.atticd.settings.listen))) ];

    # The host store is mounted over the job image's own, so every program
    # in the image has to stay in the host store too.
    system.extraDependencies = [ runnerImageRoot ];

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
        # Two jobs at once, so a long flake check does not queue every other
        # push behind it. Both build through the one host daemon, which
        # locks derivations, so overlapping jobs share work.
        runner.capacity = 2;
        container = {
          force_pull = false;
          require_docker = true;
          docker_host = "unix:///run/podman/podman.sock";
          # Jobs build through the host's Nix daemon: its socket, and the
          # host store read-only so a job can read what the daemon built.
          # A job must not run a Nix of its own on top of the host store.
          # The host keeps writing to that store (deploys build here, the
          # garbage collector deletes), and a second Nix with its own
          # database then finds paths appearing and vanishing under it.
          #
          # Root in a job is a trusted user of that daemon, which is root
          # on this host in all but name. Only run this repository's own
          # workflows here; anything else belongs on the ubuntu runner.
          options = "--volume /nix/store:/nix/store:ro --volume /nix/var/nix/daemon-socket:/nix/var/nix/daemon-socket";
          # act drops every bind that is not allow-listed here, silently apart
          # from a per-job log line, so the mounts above depend on this.
          valid_volumes = [ "/nix/store" "/nix/var/nix/daemon-socket" ];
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
    # nix-specific container options above (host store and Nix daemon) don't apply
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
