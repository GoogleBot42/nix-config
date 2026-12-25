{ pkgs, ... }:

# The Apple TV Siri Remote drives the Steam session: the clickpad and swipes
# move the focus, circling the pad scrolls, and holding the Siri button makes
# the pad a mouse. The keys are the ones the TV's own remote sends through the
# Pico-CEC (pico-cec.nix), so both remotes do the same things.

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
      # logind suspends on the sleep key (pico-cec.nix)
      power = [ "KEY_SLEEP" ];
    };

    # Steam does nothing with the mute key. The switch of tv-volume's stand-in
    # control is the TV's mute.
    commands.mute = [ "${pkgs.alsa-utils}/bin/amixer" "-q" "-D" "hw:HDMI" "sset" "Master" "toggle" ];
    deviceAllow = [ "char-alsa rw" ];

    pointer.button = "siri";
  };

  # The remote's power button also wakes the machine: a press makes the remote
  # reconnect, and the Bluetooth adapter (MediaTek MT7922, on USB) may wake
  # the machine for that. Being a USB device, the adapter counts as a person
  # for tv-wake (pico-cec.nix), so the TV turns on too.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="0e8d", ATTR{idProduct}=="0616", ATTR{power/wakeup}="enabled"
  '';
}
