{ config, lib, pkgs, ... }:

# Power outage handling for the APC Back-UPS ES 600M1 on USB. On battery: an
# ntfy alert, then a clean power-off once the outage has lasted `graceSec`, or
# at once if the battery runs low first. Mains returning before that cancels
# the power-off.
#
# The UPS is never told to cut its output (POWERDOWNFLAG is unset), because
# that would also cut whatever else is plugged into it. s0 therefore stays off
# after an outage unless the UPS itself ran flat and the firmware is set to
# power on when AC returns.

let
  cfg = config.outageShutdown;
  nut = config.power.ups.package;
  notify = config.ntfy-alerts.notify;
  host = config.networking.hostName;
  passwordFile = "/run/ups-password/password";

  # An outage shorter than this (a blip, a UPS self-test) is not reported.
  alertDelaySec = 10;
  # USB drops of the UPS that recover by themselves are not reported either.
  commLostSec = 300;

  prelude = ''
    set -u
    PATH="${lib.makeBinPath [ pkgs.coreutils config.systemd.package nut ]}"
    alerted=/run/nut/outage-alerted
    battery() {
      charge=$(timeout 5 upsc apc@localhost battery.charge 2>/dev/null) || charge="?"
      runtime=$(timeout 5 upsc apc@localhost battery.runtime 2>/dev/null) || runtime=""
      echo "Battery at $charge%, about ''${runtime:+$((''${runtime%.*} / 60))} minutes of runtime left."
    }
  '';

  # upsmon runs this for both the grace timer and a low battery. The last
  # alert gets a bounded wait: with the network down it must not hold up the
  # power-off.
  shutdownCommand = pkgs.writeShellScript "ups-shutdown" ''
    ${prelude}
    timeout 20 ${notify} service-failures urgent electric_plug \
      "${host} is shutting down: power outage" \
      "Mains power is still out, or the battery is low: powering off now. $(battery)"
    systemctl poweroff
  '';

  # upssched waits for this script, so alerts go out from their own unit:
  # an unreachable ntfy server must not delay the shutdown timer.
  onEvent = pkgs.writeShellScript "ups-event" ''
    ${prelude}
    send() { # priority tags title body
      systemd-run --quiet --no-block --collect ${notify} service-failures "$@"
    }
    case "$1" in
      outage-alert)
        touch "$alerted"
        send urgent electric_plug "Power outage: ${host} is on battery" \
          "${host} powers off once the outage has lasted ${toString cfg.graceSec} seconds. $(battery)"
        ;;
      outage-shutdown)
        upsmon -c fsd
        ;;
      online)
        # Also raised when upsmon starts, so only answer a reported outage.
        if [ -e "$alerted" ]; then
          rm "$alerted"
          send high white_check_mark "Power restored: ${host} is on mains" \
            "The shutdown is cancelled. $(battery)"
        fi
        ;;
      comm-lost)
        send high warning "UPS not responding on ${host}" \
          "No data from the UPS for ${toString commLostSec} seconds: a power outage would go unnoticed. Check its USB cable and upsdrv.service."
        ;;
      replace-battery)
        send high battery "UPS battery needs replacing on ${host}" \
          "The UPS reports that its battery is worn out. $(battery)"
        ;;
    esac
  '';
in
{
  options.outageShutdown.graceSec = lib.mkOption {
    type = lib.types.ints.positive;
    default = 180;
    description = "Seconds on battery before the machine powers off.";
  };

  config = {
    assertions = [{
      assertion = cfg.graceSec > alertDelaySec;
      message = "outageShutdown.graceSec must be longer than the ${toString alertDelaySec} s alert delay.";
    }];

    power.ups = {
      enable = true;
      mode = "standalone";

      ups.apc = {
        driver = "usbhid-ups";
        port = "auto";
        description = "APC Back-UPS ES 600M1";
        directives = [
          "vendorid = 051d"
          # The UPS only flags a low battery with two minutes left, which is
          # too tight for stopping every service and container. Judge it by
          # these thresholds instead.
          "ignorelb"
          "override.battery.runtime.low = 240"
          "override.battery.charge.low = 30"
        ];
      };

      upsd.listen = [{ address = "127.0.0.1"; }];
      users.upsmon = {
        inherit passwordFile;
        upsmon = "primary";
      };

      upsmon = {
        # Its scripts read the ntfy token and start units.
        user = "root";
        monitor.apc = {
          system = "apc@localhost";
          user = "upsmon";
          type = "primary";
        };
        settings = {
          SHUTDOWNCMD = "${shutdownCommand}";
          POWERDOWNFLAG = null;
          NOTIFYFLAG = map (event: [ event "SYSLOG+EXEC" ])
            [ "ONLINE" "ONBATT" "COMMOK" "COMMBAD" "REPLBATT" ];
        };
      };

      schedulerRules = "${pkgs.writeText "upssched.conf" ''
        CMDSCRIPT ${onEvent}
        PIPEFN /run/nut/upssched.pipe
        LOCKFN /run/nut/upssched.lock
        AT ONBATT * START-TIMER outage-alert ${toString alertDelaySec}
        AT ONBATT * START-TIMER outage-shutdown ${toString cfg.graceSec}
        AT ONLINE * CANCEL-TIMER outage-alert
        AT ONLINE * CANCEL-TIMER outage-shutdown
        AT ONLINE * EXECUTE online
        AT COMMBAD * START-TIMER comm-lost ${toString commLostSec}
        AT COMMOK * CANCEL-TIMER comm-lost
        AT REPLBATT * EXECUTE replace-battery
      ''}";
    };

    # NUT's udev rules hand the UPS to this group, which the NixOS module only
    # creates when upsmon runs as its own user.
    users.groups.nutmon = { };

    # upsd listens on loopback only, but any local process can reach it, and
    # this login can order a shutdown. It only has to match between upsd and
    # upsmon, so each boot makes its own.
    systemd.services.ups-password = {
      description = "Generate the upsd login for upsmon";
      requiredBy = [ "upsd.service" "upsmon.service" ];
      before = [ "upsd.service" "upsmon.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "ups-password";
        RuntimeDirectoryMode = "0700";
        UMask = "0077";
      };
      script = ''
        ${pkgs.coreutils}/bin/od -An -N32 -tx1 /dev/urandom | ${pkgs.coreutils}/bin/tr -d ' \n' > ${passwordFile}
      '';
    };
  };
}
