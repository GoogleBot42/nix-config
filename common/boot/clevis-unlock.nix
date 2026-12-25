{ config, lib, ... }:

# Unattended LUKS unlock: every boot.initrd.luks device has a clevis JWE at
# /secret/clevis/<name>.jwe, an sss policy over the tang gates of the other
# machines that needs `threshold` of them (two: no single machine can unlock
# another). The initrd reaches them over its own tailnet node. A JWE that
# cannot be decrypted (too few gates reachable, a gate refusing) leaves
# systemd-cryptsetup on its passphrase prompt, which the unlock sshd and the
# console answer exactly as without this module. The JWE recipe lives in the
# tang-unlock skill.

let
  cfg = config.tangUnlock;
in
{
  options.tangUnlock = {
    enable = lib.mkEnableOption "unattended LUKS unlock from the tang servers over the initrd tailnet node";

    secretsDir = lib.mkOption {
      type = lib.types.str;
      default = "/secret/clevis";
      description = "Directory holding one <luks-device-name>.jwe per boot.initrd.luks device.";
    };

    threshold = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = ''
        How many tang gates must answer before clevis runs. The number of
        shares an unlock really needs is the `t` inside the JWE; keep the two
        equal.
      '';
    };

    gates = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = map
        (host: "http://${config.machines.hosts.${host}.tailscaleIP}:${toString config.services.tang-gate.port}")
        (lib.remove config.networking.hostName (config.machines.withRole.tang or [ ]));
      defaultText = lib.literalExpression "the gate of every other machine with the tang role";
      description = "Base URLs of the tang gates, probed before clevis runs. A machine's own gate is down while it boots and is never one of them.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = lib.length cfg.gates >= cfg.threshold;
      message = "tangUnlock.enable needs at least ${toString cfg.threshold} tang gates on other machines (role tang), found ${toString (lib.length cfg.gates)}.";
    }];

    boot.initrd.tailscale.enable = true;

    boot.initrd.clevis = {
      enable = true;
      useTang = true;
      devices = lib.mapAttrs
        (name: _: { secretFile = "${cfg.secretsDir}/${name}.jwe"; })
        config.boot.initrd.luks.devices;
    };

    boot.initrd.systemd.services = {
      # clevis runs once per device and does not retry, so give tailscaled
      # time to connect and enough gates to answer first. After the deadline clevis
      # tries anyway: a failure there only costs the fallback to the
      # passphrase prompt.
      tang-gate-online = {
        description = "Wait for the tang gates over the tailnet";
        after = [ "tailscaled.service" "network-online.target" ];
        wants = [ "tailscaled.service" "network-online.target" ];
        before = [ "shutdown.target" "initrd-switch-root.target" ];
        conflicts = [ "shutdown.target" "initrd-switch-root.target" ];
        unitConfig.DefaultDependencies = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          deadline=$((SECONDS + 120))
          while [ "$SECONDS" -lt "$deadline" ]; do
            answering=0
            for gate in ${lib.escapeShellArgs cfg.gates}; do
              if /bin/curl --silent --fail --max-time 5 --output /dev/null "$gate/adv"; then
                answering=$((answering + 1))
              fi
            done
            if [ "$answering" -ge ${toString cfg.threshold} ]; then
              echo "$answering tang gates answer"
              exit 0
            fi
            sleep 2
          done
          echo "fewer than ${toString cfg.threshold} tang gates answered within 120s; clevis will fall back to the passphrase prompt" >&2
        '';
      };
    } // lib.mapAttrs'
      (name: _: lib.nameValuePair "cryptsetup-clevis-${name}" {
        after = [ "tang-gate-online.service" ];
        wants = [ "tang-gate-online.service" ];
      })
      config.boot.initrd.luks.devices;
  };
}
