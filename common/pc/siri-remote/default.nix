{ lib, config, pkgs, ... }:

# The Apple TV Siri Remote (3rd generation, USB-C, A2854) as a keyboard and
# pointer.
#
# The remote is paired like any Bluetooth device (hold Back + Volume Up for
# five seconds next to the machine; it advertises without a name until it is
# paired, then shows up under its serial number). BlueZ's HID-over-GATT plugin
# hands it to the kernel, and the daemon takes it from there: see the comment
# at the top of daemon/src/main.rs.

let
  cfg = config.siri-remote;

  package = pkgs.callPackage ./package.nix { };

  chord = lib.types.listOf lib.types.str;

  directions = {
    up = lib.mkOption { type = chord; default = [ "KEY_UP" ]; };
    down = lib.mkOption { type = chord; default = [ "KEY_DOWN" ]; };
    left = lib.mkOption { type = chord; default = [ "KEY_LEFT" ]; };
    right = lib.mkOption { type = chord; default = [ "KEY_RIGHT" ]; };
  };

  speed = what: lib.mkOption {
    type = lib.types.numbers.positive;
    default = 1;
    description = "Scales ${what}.";
  };

  keymap = pkgs.writeText "siri-remote-keymap.json" (builtins.toJSON {
    inherit (cfg) buttons commands swipe pointer;
    wake_command = cfg.wakeCommand;
    circular_scroll = cfg.circularScroll;
  });
in
{
  options.siri-remote = {
    enable = lib.mkEnableOption "the Apple TV Siri Remote (A2854) as a keyboard and pointer";

    buttons = lib.mkOption {
      type = lib.types.attrsOf chord;
      default = {
        up = [ "KEY_UP" ];
        down = [ "KEY_DOWN" ];
        left = [ "KEY_LEFT" ];
        right = [ "KEY_RIGHT" ];
        select = [ "KEY_ENTER" ];
        back = [ "KEY_ESC" ];
        play_pause = [ "KEY_PLAYPAUSE" ];
        mute = [ "KEY_MUTE" ];
        volume_up = [ "KEY_VOLUMEUP" ];
        volume_down = [ "KEY_VOLUMEDOWN" ];
      };
      description = ''
        Keys each button holds down while it is pressed, as Linux input event
        names; several keys make a chord. Buttons: tv, back, play_pause, mute,
        volume_up, volume_down, power, siri, and the clickpad's up, down,
        left, right and select (its centre). A button left out does nothing.
      '';
    };

    commands = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
      description = ''
        Program and arguments each button runs when it is pressed, as root
        inside the service's sandbox, for what no key does. A button has keys
        or a command, not both.
      '';
    };

    wakeCommand = lib.mkOption {
      type = lib.types.nullOr (lib.types.listOf lib.types.str);
      default = null;
      description = ''
        Program and arguments run, like the commands, when the remote first
        connects after the machine has slept. The remote connects only when a
        button is pressed, so this is a person arriving: the press that woke
        the machine, or the first one since something else woke it.
      '';
    };

    swipe = lib.mkOption {
      type = lib.types.nullOr (lib.types.submodule {
        options = directions // {
          speed = speed "how far a swipe moves: above 1, shorter swipes move further";
          momentum = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Whether a flick goes on for a few more steps.";
          };
        };
      });
      default = { };
      description = "Keys a swipe across the touch surface presses, once per stretch of travel. null turns swipes off.";
    };

    circularScroll = lib.mkOption {
      type = lib.types.nullOr (lib.types.submodule {
        options.speed = speed "how far a turn of the finger scrolls";
      });
      default = { };
      description = "Circling a finger on the touch surface turns the mouse wheel, like a click wheel. null leaves every touch a swipe.";
    };

    deviceAllow = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Devices the commands need, as systemd DeviceAllow entries; the service sees no others.";
    };

    pointer = lib.mkOption {
      type = lib.types.nullOr (lib.types.submodule {
        options = {
          button = lib.mkOption {
            type = lib.types.str;
            description = "The button to hold.";
          };
          speed = speed "pointer motion";
          momentum = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Whether the pointer rolls on after a flick.";
          };
        };
      });
      default = null;
      description = ''
        While this button is held the touch surface moves the mouse pointer
        and a click of the clickpad, anywhere, is the left mouse button.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    hardware.bluetooth.enable = true;
    boot.kernelModules = [ "uinput" ];

    # A remote whose connection is cut by the machine going to sleep spends
    # the next seconds trying to reconnect, which wakes a machine whose
    # Bluetooth adapter may wake it. Told to disconnect, it stays quiet until
    # a button is pressed.
    systemd.services.siri-remote-sleep = {
      description = "Disconnect the Siri Remote before sleeping";
      wantedBy = [ "sleep.target" ];
      before = [ "sleep.target" ];
      path = [ pkgs.bluez pkgs.coreutils pkgs.gnugrep ];
      serviceConfig.Type = "oneshot";
      script = ''
        for device in $(bluetoothctl devices Connected | cut -d' ' -f2); do
          if bluetoothctl info "$device" | grep -q 'Modalias: bluetooth:v004Cp0315'; then
            bluetoothctl disconnect "$device" || true
            sleep 1
          fi
        done
      '';
    };

    systemd.services.siri-remote = {
      description = "Apple TV Siri Remote as a keyboard";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = "${lib.getExe package} ${keymap}";
        Restart = "always";
        RestartSec = 5;

        # Root for the hidraw node and /dev/uinput; the capabilities are what
        # loading an HID-BPF struct_ops program takes.
        CapabilityBoundingSet = [ "CAP_BPF" "CAP_PERFMON" ];
        DevicePolicy = "closed";
        DeviceAllow = [ "char-hidraw rw" "/dev/uinput rw" ] ++ cfg.deviceAllow;
        NoNewPrivileges = true;
        PrivateNetwork = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        # For commands that talk to system services over their sockets.
        RestrictAddressFamilies = "AF_UNIX";
        RestrictNamespaces = true;
        LockPersonality = true;
      };
    };
  };
}
