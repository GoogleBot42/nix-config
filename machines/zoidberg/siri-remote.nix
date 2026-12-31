{ config, lib, pkgs, ... }:

# The Apple TV Siri Remote drives the Steam session: the clickpad and swipes
# move the focus, circling the pad scrolls, and holding the Siri button makes
# the pad a mouse. The keys are the ones the TV's own remote sends through the
# Pico-CEC (pico-cec.nix), so both remotes do the same things.

let
  # Turns the TV off over CEC (Standby, through the Pico-CEC's console), then
  # suspends. Not by the sleep key: PowerDevil claims that key with an
  # inhibitor, also from the user's service manager after a Plasma session
  # has ended, where it then does nothing with it.
  powerOff = pkgs.writeShellScript "siri-remote-power-off" ''
    console=/dev/pico-cec
    if [ -c "$console" ]; then
      ${pkgs.coreutils}/bin/stty -F "$console" raw -echo
      # The console stays open until the Pico has put the message on the
      # bus; it acts on nothing once the port is closed.
      exec 3<> "$console"
      printf 'send 0 36\r' >&3
      ${pkgs.coreutils}/bin/sleep 1
      exec 3>&-
    fi
    exec ${config.systemd.package}/bin/systemctl suspend
  '';
in
{
  siri-remote = {
    enable = true;

    buttons = {
      up = [ "KEY_UP" ];
      down = [ "KEY_DOWN" ];
      left = [ "KEY_LEFT" ];
      right = [ "KEY_RIGHT" ];
      select = [ "KEY_ENTER" ];
      back = [ "KEY_ESC" ];
      # Steam overlay, which also opens over Jellyfin
      tv = [ "KEY_LEFTSHIFT" "KEY_TAB" ];
      # Jellyfin's play/pause wherever the focus is; it ignores the media key
      play_pause = [ "KEY_K" ];
      # Steam turns these into the session volume, which is the TV's volume
      # (tv-volume)
      volume_up = [ "KEY_VOLUMEUP" ];
      volume_down = [ "KEY_VOLUMEDOWN" ];
    };

    # Steam does nothing with the mute key. The switch of tv-volume's stand-in
    # control is the TV's mute.
    # The Bluetooth adapter does not reliably count as what woke the machine
    # (pico-cec.nix), so the remote arriving is what turns the TV on.
    wakeCommand = [ (lib.getExe config.tv.turnOn) ];

    commands.power = [ "${powerOff}" ];
    commands.mute = [ "${pkgs.alsa-utils}/bin/amixer" "-q" "-D" "hw:HDMI" "sset" "Master" "toggle" ];
    # The sound card for mute, the Pico-CEC's console for power.
    deviceAllow = [ "char-alsa rw" "char-ttyACM rw" ];

    pointer.button = "siri";
  };

  # The remote's power button also wakes the machine: a press makes the remote
  # reconnect, and the Bluetooth adapter (MediaTek MT7922, on USB) may wake
  # the machine for that. wakeCommand above turns the TV on.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="0e8d", ATTR{idProduct}=="0616", ATTR{power/wakeup}="enabled"
  '';
}
