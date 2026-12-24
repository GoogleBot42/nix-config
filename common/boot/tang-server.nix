{ config, lib, pkgs, ... }:

# tang listens on the loopback only. The tailnet sees a gate on port 7500
# that answers /rec for a machine's initrd node only while the machine
# itself is off the tailnet, and reports every /rec to ntfy whatever the
# verdict. Both nodes of a machine are told apart by their pinned tailnet
# addresses (properties.nix), never by name. tailscale/acl.hujson lets only
# tag:initrd reach the port. The gate is security-critical: keep
# tang-gate.py small enough to audit.

let
  cfg = config.services.tang-gate;
  tangUrl = "http://127.0.0.1:7654";
  gate = pkgs.writers.writePython3Bin "tang-gate" { flakeIgnore = [ "E501" ]; } (builtins.readFile ./tang-gate.py);
  nodes = pkgs.writeText "tang-gate-nodes.json" (builtins.toJSON cfg.nodes);
in
{
  options.services.tang-gate = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.thisMachine.hasRole."tang" or false;
      defaultText = lib.literalExpression ''config.thisMachine.hasRole."tang"'';
      description = "Run tang behind the tailnet gate on this machine.";
    };

    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = config.thisMachine.config.tailscaleIP;
      defaultText = lib.literalExpression "config.thisMachine.config.tailscaleIP";
      description = "Tailnet address the gate binds; clevis URLs point here.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 7500;
      description = "Gate port, the same on every tang server (clients derive their probe URLs from it).";
    };

    nodes = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options.host = lib.mkOption { type = lib.types.str; description = "The machine this initrd node belongs to."; };
        options.address = lib.mkOption { type = lib.types.str; description = "Tailnet address of the machine's own node."; };
      });
      default = lib.concatMapAttrs
        (host: machine: lib.optionalAttrs
          (machine.tailscaleIP != null && machine.remoteUnlock != null && machine.remoteUnlock.tailscaleIP != null)
          { ${machine.remoteUnlock.tailscaleIP} = { inherit host; address = machine.tailscaleIP; }; })
        config.machines.hosts;
      defaultText = lib.literalExpression "every machine with tailscaleIP and remoteUnlock.tailscaleIP in its properties.nix";
      description = "The initrd nodes the gate may serve, keyed by their tailnet address.";
    };

    notify = lib.mkOption {
      type = lib.types.path;
      default = config.ntfy-alerts.notify;
      defaultText = lib.literalExpression "config.ntfy-alerts.notify";
      description = "Program called as `notify topic priority tags title body` for every recovery request.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.str;
      default = "/run/agenix/ntfy-token";
      description = "Environment file the notify program needs.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.tang = {
      enable = true;
      listenStream = [ "127.0.0.1:7654" ];
      ipAddressAllow = [ "127.0.0.1/32" ];
    };

    systemd.services.tang-gate = {
      description = "Tailnet gate in front of tang";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" "tailscaled.service" "tangd.socket" ];
      wants = [ "network-online.target" "tailscaled.service" "tangd.socket" ];
      path = [ pkgs.tailscale ];
      serviceConfig = {
        ExecStart = lib.concatStringsSep " " [
          "${gate}/bin/tang-gate"
          cfg.listenAddress
          (toString cfg.port)
          tangUrl
          cfg.notify
          nodes
        ];
        EnvironmentFile = cfg.environmentFile;
        Restart = "always";
        RestartSec = 5;

        # Root only for the ntfy spool (a refused request must still reach
        # the owner when ntfy is down); everything else is taken away.
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ReadWritePaths = [ "-/var/lib/ntfy-spool" ];
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
      };
    };
  };
}
