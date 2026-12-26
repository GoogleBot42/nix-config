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

  # Clients name the address upsd binds, never `localhost`: that also resolves
  # to ::1, where any local process could pose as upsd.
  upsName = "apc@127.0.0.1";

  # Owned by the unprivileged upsmon user. Files here request an alert by name;
  # root acts on their existence only, never on their content.
  eventDir = "/run/ups-events";

  # upsd's answers reach root shells. Only plain digits may pass: bash
  # arithmetic would execute a command substitution hidden in the value.
  batteryStatus = ''
    set -u
    PATH="${lib.makeBinPath [ pkgs.coreutils config.systemd.package nut ]}"
    reading() {
      local value
      value=$(timeout 5 upsc ${upsName} "$1" 2>/dev/null) || value=""
      value=''${value%%.*}
      case "$value" in
        "" | *[!0-9]*) ;;
        *) echo "$value" ;;
      esac
    }
    battery() {
      local charge runtime
      charge=$(reading battery.charge)
      runtime=$(reading battery.runtime)
      [ -z "$runtime" ] || runtime=$((10#$runtime / 60))
      echo "Battery at ''${charge:-?}%, about ''${runtime:-?} minutes of runtime left."
    }
  '';

  # upsmon's root parent runs this for both the grace timer and a low battery.
  # The last alert gets a bounded wait: with the network down it must not hold
  # up the power-off.
  shutdownCommand = pkgs.writeShellScript "ups-shutdown" ''
    ${batteryStatus}
    timeout 20 ${notify} service-failures urgent electric_plug \
      "${host} is shutting down: power outage" \
      "Mains power is still out, or the battery is low: powering off now. $(battery)"
    systemctl poweroff
  '';

  # Runs as the unprivileged upsmon user.
  onEvent = pkgs.writeShellScript "ups-event" ''
    set -u
    PATH="${lib.makeBinPath [ pkgs.coreutils nut ]}"
    cd ${eventDir} || exit 1
    case "$1" in
      outage-shutdown)
        upsmon -c fsd
        ;;
      outage-alert)
        touch outage-reported outage-alert
        ;;
      online)
        # Also raised when upsmon starts, so only answer a reported outage.
        if [ -e outage-reported ]; then
          rm outage-reported
          touch power-restored
        fi
        ;;
      comm-lost | replace-battery)
        touch "$1"
        ;;
    esac
  '';

  # Sent by root, which can read the ntfy token, when upsmon's side requests
  # them. `body` is shell text inside double quotes.
  alerts = {
    outage-alert = {
      priority = "urgent";
      tags = "electric_plug";
      title = "Power outage: ${host} is on battery";
      body = "${host} powers off once the outage has lasted ${toString cfg.graceSec} seconds. $(battery)";
    };
    power-restored = {
      priority = "high";
      tags = "white_check_mark";
      title = "Power restored: ${host} is on mains";
      body = "The shutdown is cancelled. $(battery)";
    };
    comm-lost = {
      priority = "high";
      tags = "warning";
      title = "UPS not responding on ${host}";
      body = "No data from the UPS for ${toString commLostSec} seconds: a power outage would go unnoticed. Check its USB cable and upsdrv.service.";
    };
    replace-battery = {
      priority = "high";
      tags = "battery";
      title = "UPS battery needs replacing on ${host}";
      body = "The UPS reports that its battery is worn out. $(battery)";
    };
  };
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
        # Unprivileged; NUT keeps a root parent that only runs SHUTDOWNCMD.
        user = "nutmon";
        monitor.apc = {
          system = upsName;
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
        PIPEFN ${eventDir}/upssched.pipe
        LOCKFN ${eventDir}/upssched.lock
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

    systemd.tmpfiles.rules = [ "d ${eventDir} 0700 nutmon nutmon -" ];

    systemd.paths = lib.mapAttrs'
      (name: _: lib.nameValuePair "ups-notify-${name}" {
        description = "Watch for the UPS alert ${name}";
        wantedBy = [ "multi-user.target" ];
        pathConfig.PathExists = "${eventDir}/${name}";
      })
      alerts;

    # upsd listens on loopback only, but any local process can reach it, and
    # this login can order a shutdown. It only has to match between upsd and
    # upsmon, so each boot makes its own.
    systemd.services = lib.mapAttrs'
      (name: alert: lib.nameValuePair "ups-notify-${name}" {
        description = "Send the UPS alert ${name}";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = pkgs.writeShellScript "ups-notify-${name}" ''
            ${batteryStatus}
            rm -rf ${eventDir}/${name}
            ${notify} service-failures ${alert.priority} ${alert.tags} "${alert.title}" "${alert.body}"
          '';
        };
      })
      alerts // {
      ups-password = {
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
  };
}
