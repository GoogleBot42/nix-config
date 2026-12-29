{ config, lib, pkgs, ... }:

# This laptop's screen on the TV: Sunshine here, Moonlight on zoidberg
# ("Moonlight" in its Steam library), reached over the tailnet, so no port is
# opened on whatever network the laptop happens to be on.
#
# Nothing runs until asked for:
#   tv-stream mirror   the laptop's own screen
#   tv-stream extend   a new 1080p display beside it, arranged in Display
#                      Settings like any monitor
#   tv-stream stop
#
# First use: set a login at https://localhost:47990, add host "howl" in
# Moonlight on zoidberg and enter the PIN it shows on that page.

let
  sunshine = lib.getExe config.services.sunshine.package;

  # KWin names a virtual output "Virtual-<name>"
  displayName = "TV";
  # krfb-virtualmonitor serves the display it creates over VNC as well; nothing
  # uses that, so it gets a throwaway password and a port of its own
  vncPort = 5959;

  tvStream = pkgs.writeShellApplication {
    name = "tv-stream";
    runtimeInputs = [ pkgs.systemd pkgs.coreutils ];
    text = ''
      stop() {
        systemctl --user stop tv-stream.service tv-stream-display.service 2>/dev/null || true
      }

      case "''${1:-}" in
        mirror)
          stop
          systemd-run --user --quiet --collect --unit=tv-stream \
            ${sunshine} capture=kwin
          ;;
        extend)
          stop
          systemd-run --user --quiet --collect --unit=tv-stream-display \
            ${pkgs.kdePackages.krfb}/bin/krfb-virtualmonitor \
            --name ${displayName} --resolution 1920x1080 --port ${toString vncPort} \
            --password "$(head -c 18 /dev/urandom | base64)"
          # the output has to exist before Sunshine looks for it
          sleep 2
          systemd-run --user --quiet --collect --unit=tv-stream \
            --property=BindsTo=tv-stream-display.service \
            ${sunshine} capture=kwin output_name=Virtual-${displayName}
          ;;
        stop)
          stop
          ;;
        *)
          echo "usage: tv-stream mirror|extend|stop" >&2
          exit 64
          ;;
      esac
    '';
  };
in
{
  # The module supplies the uinput access Moonlight's keyboard, mouse and
  # gamepad input needs; its own service stays off in favour of tv-stream.
  services.sunshine = {
    enable = true;
    autoStart = false;
  };

  environment.systemPackages = [ tvStream ];
}
