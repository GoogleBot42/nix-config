{ lib, pkgs, ... }:

# The TV and this machine follow each other's power state through a Pico-CEC
# (git.neet.dev/zuckerberg/pico-cec) plugged into a spare HDMI input of the TV
# and a USB port here. The Pico pretends to sit on this machine's HDMI input,
# turns the TV remote's keys into keyboard keys, and:
#
#   TV turns on at our input  -> Pico wakes us over USB (remote wakeup)
#   TV turns off              -> Pico presses the sleep key, logind suspends
#   we resume from sleep      -> we tell the TV to turn on (below)
#
# The Pico's own settings (HDMI address, key map) live on the Pico.

let
  usbVendor = "cafe";
  usbProduct = "4005";
  console = "/dev/pico-cec";

  # The HDMI address of the TV input this machine is plugged into (1.0.0.0 is
  # HDMI 1), as the four hex digits CEC uses.
  hdmiAddress = "1000";

  # Wake sources that mean a person is there: a controller, keyboard or the
  # Pico, all USB devices. Anything else that can wake the machine
  # (Wake-on-LAN for deploys and remote access) must leave the TV off. The
  # power button cannot be told apart: its wake source counts an event on
  # every resume, whatever caused it. Nor can the Bluetooth adapter be relied
  # on: its USB controller may come back from sleep reset, the count with it.
  # A Bluetooth remote that woke the machine is noticed when it connects
  # (siri-remote.nix).
  wakeEvents = pkgs.writeShellScript "user-wake-events" ''
    for source in /sys/class/wakeup/wakeup*; do
      name=$(cat "$source/name" 2>/dev/null) || continue
      device=$(readlink -f "$source/device" 2>/dev/null)
      case "$device" in
        */usb[0-9]*/*) echo "$name $(cat "$source/event_count")" ;;
      esac
    done | sort
  '';

  # Turns the TV on and brings it to this machine's input.
  tvOn = pkgs.writeShellApplication {
    name = "tv-on";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      for _ in $(seq 20); do
        [ -c ${console} ] && break
        sleep 0.5
      done
      if ! [ -c ${console} ]; then
        echo "Pico-CEC console did not appear" >&2
        exit 1
      fi

      # Without raw mode the tty echoes the console's own output back at
      # it as input.
      stty -F ${console} raw -echo
      # Image View On to the TV, then Active Source to everyone so it
      # switches to our input. The console stays open until the Pico has
      # put each message on the bus; it acts on nothing once the port is
      # closed.
      exec 3<> ${console}
      printf 'send 0 04\r' >&3
      sleep 2
      printf 'send f 82 %s %s\r' "${lib.substring 0 2 hdmiAddress}" "${lib.substring 2 2 hdmiAddress}" >&3
      sleep 1
      exec 3>&-
    '';
  };

  tvWake = pkgs.writeShellApplication {
    name = "tv-wake";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      state=/run/tv-wake

      case "$1" in
        before-sleep)
          mkdir -p "$state"
          ${wakeEvents} > "$state/before"
          ;;
        after-resume)
          # A wake source that is new or has counted another event since we
          # went to sleep is what woke us.
          if [ -f "$state/before" ] && [ -z "$(${wakeEvents} | comm -13 "$state/before" -)" ]; then
            echo "not woken by a person, leaving the TV alone"
            exit 0
          fi

          exec ${lib.getExe tvOn}
          ;;
      esac
    '';
  };
in
{
  options.tv.turnOn = lib.mkOption {
    type = lib.types.package;
    readOnly = true;
    description = "Program that turns the TV on and brings it to this machine's input.";
  };

  config = {
    tv.turnOn = tvOn;

    services.udev.extraRules = ''
      # Pico-CEC: may wake the machine, and its serial console gets a stable name
      ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="${usbVendor}", ATTR{idProduct}=="${usbProduct}", ATTR{power/wakeup}="enabled"
      SUBSYSTEM=="tty", ATTRS{idVendor}=="${usbVendor}", ATTRS{idProduct}=="${usbProduct}", SYMLINK+="pico-cec"
      # ModemManager probes any serial port for a modem: it would type AT
      # commands into the console and leave the port's line settings changed
      SUBSYSTEM=="usb", ATTR{idVendor}=="${usbVendor}", ATTR{idProduct}=="${usbProduct}", ENV{ID_MM_DEVICE_IGNORE}="1"
      SUBSYSTEM=="tty", ATTRS{idVendor}=="${usbVendor}", ATTRS{idProduct}=="${usbProduct}", ENV{ID_MM_PORT_IGNORE}="1"
    '';

    # The Pico announces the TV turning off as a sleep key press.
    services.logind.settings.Login.HandleSuspendKey = "suspend";

    # Started before sleeping and stopped once sleep.target is released, which
    # is after resume.
    systemd.services.tv-wake = {
      description = "Turn the TV on when a person wakes the machine";
      wantedBy = [ "sleep.target" ];
      before = [ "sleep.target" ];
      unitConfig.StopWhenUnneeded = true;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${lib.getExe tvWake} before-sleep";
        ExecStop = "${lib.getExe tvWake} after-resume";
      };
    };
  };
}
