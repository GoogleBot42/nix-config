{ config, lib, pkgs, ... }:

# A tailnet node of its own inside the initrd, so a machine can be reached
# over Tailscale before its root filesystem is open. The node is a separate
# "<host>-initrd" identity tagged tag:initrd (tailscale/acl.hujson: only
# workstations reach it, and only on the ssh port) whose tailscaled state is
# pre-seeded as an initrd secret: no auth key is ever present in the initrd.
# The seeded prefs carry netfilter-mode=off and accept-dns=false (the
# initrd-tailscale-unlock skill); the initrd has no iptables and no resolver.

let
  cfg = config.boot.initrd.tailscale;
  socket = "/run/tailscale/tailscaled.sock";
  stateFile = "/etc/tailscale/tailscaled.state";
  tailscale = pkgs.writeShellScript "tailscale" ''
    exec ${pkgs.tailscale}/bin/tailscale --socket=${socket} "$@"
  '';
in
{
  options.boot.initrd.tailscale = {
    enable = lib.mkEnableOption "a tailscaled node inside the initrd";

    stateFile = lib.mkOption {
      type = lib.types.str;
      default = "/secret/tailscale-initrd.state";
      description = "Pre-seeded tailscaled state of the <host>-initrd node, appended to the initrd as a secret.";
    };

    nameservers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "1.1.1.1" "9.9.9.9" ];
      description = ''
        Resolvers tailscaled uses to find the control plane and the DERP
        relays. The initrd runs no resolver of its own, and the machine's
        stage-2 nameservers may be a local one that is not up yet.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    boot.initrd.network.enable = true;
    boot.initrd.kernelModules = [ "tun" ];

    # Secrets live in /boot unencrypted: whoever reads /boot can impersonate
    # this node, so the ACL must never let tag:initrd open a connection.
    boot.initrd.secrets.${stateFile} = cfg.stateFile;

    boot.initrd.systemd = {
      extraBin.tailscale = tailscale;
      storePaths = [ "${pkgs.tailscale}/bin/tailscaled" "${pkgs.tailscale}/bin/tailscale" tailscale ];

      contents."/etc/resolv.conf".text =
        lib.concatMapStrings (ns: "nameserver ${ns}\n") cfg.nameservers;
      contents."/etc/ssl/certs/ca-certificates.crt".source = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";

      # Removing tailscale0 and its routes sends netlink events to networkd's
      # activation sockets. Upstream stops only the service for the root
      # switch, so an event that lands once it is down starts it again; stage 2
      # then inherits a running unit whose process the switch has killed, and
      # everything bound to systemd-networkd.service fails. A socket with a
      # pending stop job activates nothing.
      sockets = lib.genAttrs [
        "systemd-networkd"
        "systemd-networkd-varlink"
        "systemd-networkd-varlink-metrics"
        "systemd-networkd-resolve-hook"
      ]
        (_: {
          before = [ "initrd-switch-root.target" ];
          conflicts = [ "initrd-switch-root.target" ];
        });

      services.tailscaled = {
        description = "Tailscale node of the initrd";
        wantedBy = [ "initrd.target" ];
        # Ordered after networkd itself so it is stopped first: the two share
        # no unit that is part of the root switch.
        after = [ "network.target" "systemd-networkd.service" ];
        wants = [ "network.target" ];

        # Stop before the root switch so the TUN device and policy routes
        # are gone when stage 2 starts its own tailscaled.
        before = [ "shutdown.target" "initrd-switch-root.target" ];
        conflicts = [ "shutdown.target" "initrd-switch-root.target" ];
        unitConfig.DefaultDependencies = false;

        serviceConfig = {
          Type = "notify";
          ExecStart = lib.concatStringsSep " " [
            "${pkgs.tailscale}/bin/tailscaled"
            "--state=${stateFile}"
            "--statedir=/run/tailscale"
            "--socket=${socket}"
            "--tun=tailscale0"
            "--no-logs-no-support"
          ];
          RuntimeDirectory = "tailscale";
          Restart = "on-failure";
          RestartSec = 2;
        };
      };
    };
  };
}
