{ config, lib, pkgs, ... }:

let
  cfg = config.ntfy-alerts;
  recoveryTimeoutSec = lib.foldl' lib.max 0
    (lib.mapAttrsToList (_: check: check.delaySec) cfg.recoveryChecks) + 60;
in
{
  config = lib.mkIf config.thisMachine.hasRole."ntfy" {
    systemd.services."ntfy-failure@" = {
      description = "Send ntfy alert for failed unit %i";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        EnvironmentFile = "/run/agenix/ntfy-token";
        TimeoutStartSec = recoveryTimeoutSec;
        ExecStart = "${pkgs.writeShellScript "ntfy-failure-notify" ''
          unit="$1"
          # Prevent infinite recursion if this service itself fails
          [[ "$unit" == ntfy-failure@* ]] && exit 0
          ignored_units=(${lib.concatMapStringsSep " " (u: lib.escapeShellArg u) cfg.ignoredUnits})
          for ignored in "''${ignored_units[@]}"; do
            if [[ "$unit" == "$ignored" ]]; then
              exit 0
            fi
          done
          ignored_unit_patterns=(${lib.concatMapStringsSep " " (u: lib.escapeShellArg u) cfg.ignoredUnitPatterns})
          for ignored_pattern in "''${ignored_unit_patterns[@]}"; do
            if [[ "$unit" == $ignored_pattern ]]; then
              exit 0
            fi
          done
          ${lib.concatStringsSep "\n" (lib.mapAttrsToList (unit: check: ''
            if [[ "$unit" == ${lib.escapeShellArg unit} ]]; then
              sleep ${toString check.delaySec}
              if (
                ${check.check}
              ); then
                exit 0
              fi
            fi
          '') cfg.recoveryChecks)}
          logfile=$(mktemp)
          trap 'rm -f "$logfile"' EXIT
          ${pkgs.systemd}/bin/journalctl -u "$unit" -n 50 --no-pager -o short > "$logfile" 2>/dev/null \
            || echo "(no logs available)" > "$logfile"
          ${cfg.notify} service-failures high rotating_light \
            "Service failure on ${cfg.hostLabel}" "Unit $unit failed at $(date +%c)" \
            "$logfile" "$unit.log"
        ''} %i";
      };
    };

    # systemd-coredumpd must not be wanted by sysinit.target while every
    # service carries the OnFailure= below. Its ExecCondition fails on kernels
    # without PIDFD_INFO_COREDUMP (6.12, 6.18), which fails
    # systemd-coredump-register; that starts ntfy-failure@, whose default
    # dependency on sysinit.target starts systemd-coredumpd again. The loop
    # runs fast enough that boot never reaches multi-user.target. Core dumps
    # are still handled through systemd-coredump.socket and core_pattern.
    systemd.services.systemd-coredumpd.wantedBy = lib.mkForce [ ];

    # Apply OnFailure to all services via a systemd drop-in
    systemd.packages = [
      (pkgs.runCommand "ntfy-on-failure-dropin" { } ''
        mkdir -p $out/lib/systemd/system/service.d
        cat > $out/lib/systemd/system/service.d/ntfy-on-failure.conf <<'EOF'
        [Unit]
        OnFailure=ntfy-failure@%N.service
        EOF
      '')
    ];
  };
}
