# Boot smoke test: start a machine's real NixOS configuration in a QEMU guest,
# on that machine's own kernel, and require that boot finishes.
#
# The guest is the machine's module list plus the NixOS test harness, so every
# unit, drop-in and kernel the machine would get is what boots here. What a
# guest cannot reproduce is replaced: the bootloader, disk unlock and
# filesystems (the harness boots the kernel directly on a scratch disk) and the
# agenix secrets (see `stubSecrets`). Hardware, the real network and anything
# that needs a real secret are therefore outside what this test proves.
{ hostPkgs, lib, nixosLib, hostname, nixosConfiguration }:
let
  guestSystem = nixosConfiguration.pkgs.stdenv.hostPlatform.system;
  emulated = guestSystem != hostPkgs.stdenv.hostPlatform.system;

  # Every agenix secret decrypts to the same placeholder under a throwaway
  # identity. Units that only need their secret file to exist start as they do
  # on the machine; units that need its content fail, which the test tolerates.
  stubAge = hostPkgs.runCommand "boot-test-age" { nativeBuildInputs = [ hostPkgs.age ]; } ''
    mkdir $out
    age-keygen -o $out/identity
    echo boot-test-placeholder | age --encrypt -r "$(age-keygen -y $out/identity)" -o $out/secret.age
  '';

  stubSecrets = { lib, ... }: {
    options.age.secrets = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        config.file = lib.mkForce "${stubAge}/secret.age";
      });
    };
    config.age.identityPaths = lib.mkForce [ "${stubAge}/identity" ];
  };

  guest = { config, lib, ... }: {
    # An early console is a fixed address on the machine's own board; writing
    # to it on the guest's stops the kernel before its first message.
    options.boot.kernelParams = lib.mkOption {
      apply = lib.filter (param: !lib.hasPrefix "earlycon=" param);
    };

    # A workspace is a second system the guest would have to bring up on its
    # empty scratch disk; an Incus one unpacks a multi-gigabyte image first,
    # which outlasts the boot timeout. Workspaces stay defined; they are only
    # left out of the boot.
    options.sandboxed-workspace.workspaces = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        config.autoStart = lib.mkForce false;
      });
    };

    config = {
      virtualisation = {
        cores = 4;
        memorySize = 4096;
        diskSize = 16384;
        # The harness's own QEMU build only emulates the build host's CPU.
        qemu.package = lib.mkIf emulated (lib.mkForce hostPkgs.qemu);
      };

      # There is no encrypted disk to unlock, and the unlock paths read key
      # files that exist only on the machine.
      remoteLuksUnlock.enable = lib.mkForce false;
      tangUnlock.enable = lib.mkForce false;
      boot.initrd.clevis.enable = lib.mkForce false;

      # The harness replaces the machine's filesystems with its own, so there
      # is no bcachefs filesystem left to scrub.
      services.bcachefs.autoScrub.enable = lib.mkForce false;

      # Where a machine and the harness both insist on a value, the harness's
      # is the one a guest can run with: its NIC names, its clock.
      networking.usePredictableInterfaceNames = lib.mkForce false;
      services.timesyncd.enable = lib.mkForce false;

      # Nothing in the build sandbox answers DHCP or DNS; without this each
      # machine spends minutes of the boot waiting for a network.
      systemd.network.wait-online.enable = lib.mkForce false;
      systemd.services.NetworkManager-wait-online.enable = lib.mkForce false;

      # pgs waits before starting for the address it serves SSH on, which is
      # the machine's Tailscale one and never comes up here; the wait holds
      # up the boot until the unit's start timeout.
      systemd.services.pgs = lib.mkIf config.services.pgs.enable {
        serviceConfig.TimeoutStartSec = lib.mkForce 30;
      };
    };
  };
in
nixosLib.runTest {
  name = "boot-${hostname}";
  inherit hostPkgs;

  node.specialArgs = {
    inherit (nixosConfiguration._module.specialArgs) allModules nixos-hardware;
  };

  nodes.${hostname} = {
    imports = nixosConfiguration._module.args.modules ++ [ stubSecrets guest ];
  };

  testScript = ''
    import datetime

    machine = machines[0]
    machine.start()

    # The whole point: boot must finish. A unit that fails is fine (most
    # failures here come from the missing hardware and secrets); a boot that
    # never gets this far is what took a machine down.
    try:
        machine.wait_for_unit("multi-user.target", timeout=datetime.timedelta(minutes=${toString (if emulated then 45 else 15)}))
    except Exception as e:
        raise Exception("${hostname} did not finish booting (multi-user.target not reached); see the console output above") from e

    # Still reachable for a repair.
    machine.wait_for_open_port(22)

    # For whoever reads a failed run: what failed to start, most often first.
    print(machine.succeed(
        "journalctl -b -o cat --no-pager -t systemd"
        " | { grep -oE '^Failed to start .*' || true; } | sort | uniq -c | sort -rn | head -20"
    ))

    print(machine.succeed("systemctl list-units --failed --no-pager || true"))
  '';
}
