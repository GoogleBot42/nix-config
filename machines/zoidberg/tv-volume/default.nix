{ config, pkgs, ... }:

# The TV's volume is this machine's volume. The HDMI output stays at full
# scale; the volume slider, media keys and controller bindings move a stand-in
# "hardware" control on the HDMI sound card, and tv-volume keeps that control
# and the TV in step over the TV's control API (webOS SSAP), in both
# directions.
#
# The TV has no Internet access; the router lets this machine, and nothing
# else, reach its control port (machines/leela/networking.nix, tvControl).

let
  tv = "192.168.8.192";

  # The ALSA id of the HDMI sound card (/proc/asound/cards) and the name of
  # the stand-in control. "Master" is what the mixer paths below refer to.
  card = "HDMI";
  control = "Master";

  # The most a single change from this machine may raise the TV's level. A
  # program that sets the volume to 100 % in one go is refused; dragging the
  # slider or stepping with the volume keys stays well under it.
  maxStepUp = 15;

  daemon = pkgs.writers.writePython3Bin "tv-volume"
    {
      libraries = with pkgs.python3Packages; [ pyalsaaudio websockets ];
      flakeIgnore = [ "E501" ];
    }
    (builtins.replaceStrings [ "@registration@" ] [ "${./registration.json}" ]
      (builtins.readFile ./tv-volume.py));

  # User-defined controls hold a value and do nothing else. Without dB
  # information PipeWire maps the 0-100 range straight onto the volume slider,
  # which is also the TV's own scale.
  controlState = pkgs.writeText "tv-volume-control.state" ''
    state.${card} {
      control.1 {
        iface MIXER
        name '${control} Playback Volume'
        value 10
        comment {
          access 'read write user'
          type INTEGER
          count 1
          range '0 - 100'
        }
      }
      control.2 {
        iface MIXER
        name '${control} Playback Switch'
        value true
        comment {
          access 'read write user'
          type BOOLEAN
          count 1
        }
      }
    }
  '';

  # PipeWire's own description of every HDMI output, with the stand-in control
  # added as its volume and mute. Which output the TV is on depends on the
  # GPU connector in use, so all of them get it.
  mixerPaths = pkgs.runCommand "hdmi-mixer-paths" { } ''
    mkdir -p $out
    for path in ${pkgs.pipewire}/share/alsa-card-profile/mixer/paths/hdmi-output-*.conf; do
      {
        cat "$path"
        printf '\n[Element ${control}]\nswitch = mute\nvolume = merge\n'
      } > "$out/$(basename "$path")"
    done
  '';
in
{
  age.secrets.lg-tv-client-key.file = "${config.inputs.secrets}/lg-tv-client-key.age";

  # PipeWire looks here first, file by file, and falls back to its own copy
  # for the paths this directory does not have.
  environment.etc."alsa-card-profile/mixer/paths".source = mixerPaths;

  # The control has to exist before the session's audio manager looks at the
  # card, or the output falls back to software volume.
  systemd.services.tv-volume-control = {
    description = "Create the stand-in volume control on the HDMI sound card";
    wantedBy = [ "multi-user.target" ];
    before = [ "display-manager.service" "tv-volume.service" ];
    after = [ "sound.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ pkgs.alsa-utils ];
    script = ''
      if ! amixer -D hw:${card} sget ${control} > /dev/null 2>&1; then
        # alsactl also reports every control of the card the file leaves out
        alsactl -f ${controlState} restore ${card} || true
        amixer -D hw:${card} sget ${control} > /dev/null
      fi
    '';
  };

  systemd.services.tv-volume = {
    description = "Keep the HDMI volume control and the TV's volume in step";
    wantedBy = [ "multi-user.target" ];
    requires = [ "tv-volume-control.service" ];
    after = [ "tv-volume-control.service" "network.target" ];
    serviceConfig = {
      ExecStart = "${daemon}/bin/tv-volume run ${tv} ${card} ${control} %d/client-key ${toString maxStepUp}";
      LoadCredential = "client-key:${config.age.secrets.lg-tv-client-key.path}";
      DynamicUser = true;
      SupplementaryGroups = [ "audio" ];
      Restart = "always";
      RestartSec = 10;
    };
  };

  environment.systemPackages = [ daemon ];
}
