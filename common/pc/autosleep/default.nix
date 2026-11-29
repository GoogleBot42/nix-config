{ lib, config, pkgs, ... }:

let
  cfg = config.autosleep;

  daemon = pkgs.writers.writePython3Bin "autosleep"
    {
      libraries = [ pkgs.python3Packages.evdev ];
      flakeIgnore = [ "E501" ];
    }
    (builtins.readFile ./autosleep.py);
in
{
  options.autosleep = {
    enable = lib.mkEnableOption "suspending the machine when no input arrives and nothing is playing";

    idleMinutes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 20;
      description = "Minutes without input, audio, inhibitors or remote logins before suspending.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.autosleep = {
      description = "Suspend when idle and nothing is playing";
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.systemd pkgs.util-linux pkgs.pipewire pkgs.coreutils pkgs.xinput ];
      serviceConfig = {
        ExecStart = "${daemon}/bin/autosleep ${toString cfg.idleMinutes}";
        Restart = "always";
        RestartSec = 30;
      };
    };
  };
}
