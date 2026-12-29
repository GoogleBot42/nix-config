{ config, lib, pkgs, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./pico-cec.nix
    ./siri-remote.nix
    ./tv-volume
  ];

  steamvr.amdgpuHighPriority = true;

  # Login DE Option: Kodi
  services.xserver.desktopManager.kodi.enable = true;
  services.xserver.desktopManager.kodi.package =
    (
      pkgs.kodi.passthru.withPackages (kodiPackages: with kodiPackages; [
        jellyfin
        joystick
      ])
    );
  services.mount-samba.enable = true;
  ntfy-alerts.ignoredUnitPatterns = [ "drkonqi-coredump-processor@*" ];

  # wireless xbox controller support
  hardware.xone.enable = true;
  boot.kernelModules = [ "xone-wired" "xone-dongle" ];
  hardware.enableRedistributableFirmware = true;
  hardware.enableAllFirmware = true;

  # ROCm
  hardware.graphics.extraPackages = with pkgs; [
    rocmPackages.clr.icd
    rocmPackages.clr
  ];
  systemd.tmpfiles.rules = [
    "L+    /opt/rocm/hip   -    -    -     -    ${pkgs.rocmPackages.clr}"
  ];

  # Boots straight into Steam's fullscreen UI; "Switch to Desktop" in its
  # power menu lands in Plasma Bigscreen, and logging out of that reaches
  # the greeter for the other accounts.
  services.displayManager.defaultSession = "steam-tv";
  steam-tv =
    let
      papirus = name: "${pkgs.papirus-icon-theme}/share/icons/Papirus/128x128/apps/${name}.svg";
      servarrLogo = name: sha256: pkgs.fetchurl {
        url = "https://raw.githubusercontent.com/${name}/${name}/develop/Logo/512.png";
        inherit sha256;
      };

      # jellyfin-desktop only acts on a controller it has an input map for,
      # and the gamepad Steam Input emulates announces itself as "Steam
      # Controller", a name none of its built-in maps match. Maps are read
      # from each profile's inputmaps directory at startup, so the map is
      # dropped into every profile before the app starts.
      steamInputGamepadMap = pkgs.writeText "steam-input-gamepad.json" (builtins.toJSON {
        name = "Steam Input Gamepad";
        idmatcher = "Steam Controller";
        # SDL numbers the emulated pad's buttons in kernel order:
        # A B X Y LB RB View Menu Guide L3 R3
        mapping = {
          KEY_BUTTON_0 = "enter"; # A: select
          KEY_BUTTON_1 = { short = "back"; long = "home"; }; # B: back, hold for home
          KEY_BUTTON_2 = "play_pause"; # X
          KEY_BUTTON_3 = "toggle_subtitles"; # Y: captions on/off
          # seek_* skip by the fixed lengths set in Jellyfin's playback
          # settings; step_* would jump chapters, or episodes without them
          KEY_BUTTON_4 = "seek_backward"; # LB
          KEY_BUTTON_5 = "seek_forward"; # RB
          KEY_BUTTON_6 = "search"; # View
          KEY_BUTTON_7 = "home"; # Menu
          KEY_HAT_UP = "up";
          KEY_HAT_DOWN = "down";
          KEY_HAT_LEFT = "left";
          KEY_HAT_RIGHT = "right";
          KEY_AXIS_0_UP = "left"; # left stick: navigate
          KEY_AXIS_0_DOWN = "right";
          KEY_AXIS_1_UP = "up";
          KEY_AXIS_1_DOWN = "down";
          KEY_AXIS_4_UP = "increase_volume"; # right stick up/down: volume
          KEY_AXIS_4_DOWN = "decrease_volume";
          # triggers deliberately unbound: SDL reports a trigger as an axis
          # resting at its minimum, so a release never arrives as a key-up
          # and the bound action repeats until the app is restarted
        };
      });
      # Steam layout for Jellyfin on the 2026 Steam Controller: a plain
      # gamepad except that the right pad is a mouse, with the right trigger
      # clicking only while that pad is touched, and the triggers otherwise
      # idle (their analogue travel made the player seek without end).
      mkLayout = import ../../common/pc/steam-tv/layout.nix { inherit lib; };
      jellyfinLayout = pkgs.writeText "jellyfin_neptune.vdf" (mkLayout {
        title = "Jellyfin";
        description = "Gamepad with the right pad as a mouse and the right trigger as its click";
        controllerType = "controller_neptune";
        groups = [
          {
            id = 0;
            source = "button_diamond";
            mode = "four_buttons";
            inputs = {
              button_a = "xinput_button A";
              button_b = "xinput_button B";
              button_x = "xinput_button X";
              button_y = "xinput_button Y";
            };
          }
          {
            id = 1;
            source = "dpad";
            mode = "dpad";
            inputs = {
              dpad_north = "xinput_button DPAD_UP";
              dpad_south = "xinput_button DPAD_DOWN";
              dpad_east = "xinput_button DPAD_RIGHT";
              dpad_west = "xinput_button DPAD_LEFT";
            };
          }
          {
            id = 2;
            source = "left_trackpad";
            mode = "dpad";
            inputs = {
              dpad_north = "xinput_button DPAD_UP";
              dpad_south = "xinput_button DPAD_DOWN";
              dpad_east = "xinput_button DPAD_RIGHT";
              dpad_west = "xinput_button DPAD_LEFT";
            };
          }
          {
            id = 3;
            source = "joystick";
            mode = "joystick_move";
            inputs.click = "xinput_button JOYSTICK_LEFT";
            settings.deadzone_inner_radius = 7199;
          }
          {
            id = 4;
            source = "right_joystick";
            mode = "joystick_move";
            inputs.click = "xinput_button JOYSTICK_RIGHT";
          }
          {
            id = 5;
            source = "right_trackpad";
            mode = "absolute_mouse";
            inputs = {
              click = "mouse_button LEFT";
              touch = "mode_shift right_trigger 8";
            };
          }
          { id = 6; source = "left_trigger"; mode = "trigger"; }
          { id = 7; source = "right_trigger"; mode = "trigger"; }
          {
            id = 8;
            source = "right_trigger";
            mode = "trigger";
            modeshift = true;
            inputs.click = "mouse_button LEFT";
          }
          {
            id = 9;
            source = "switch";
            mode = "switches";
            inputs = {
              button_escape = "xinput_button start";
              button_menu = "xinput_button select";
              left_bumper = "xinput_button shoulder_left";
              right_bumper = "xinput_button shoulder_right";
            };
          }
        ];
      });

      jellyfinTv = pkgs.writeShellScript "jellyfin-desktop-tv" ''
        for maps in "$HOME"/.local/share/jellyfin-desktop/profiles/*/inputmaps; do
          [ -d "$maps" ] && install -m 644 ${steamInputGamepadMap} "$maps/steam-input-gamepad.json"
        done
        exec ${pkgs.jellyfin-desktop}/bin/jellyfin-desktop "$@"
      '';
    in
    {
      enable = true;
      # 4K TV: 2x makes text readable from the couch; Steam's UI scales itself
      scale = 2;
      webApps = {
        Chromium = {
          url = "https://duckduckgo.com";
          kiosk = false;
          icon = papirus "chromium";
        };
        YouTube = {
          url = "https://www.youtube.com/tv";
          tvUserAgent = true;
          icon = papirus "youtube";
        };
        Sonarr = {
          url = "https://sonarr.s0.neet.dev";
          icon = servarrLogo "Sonarr" "14krc814lnjwk8rzjsdch20d747p889ayxcis9yqgm74lifz20r2";
        };
        Radarr = {
          url = "https://radarr.s0.neet.dev";
          icon = servarrLogo "Radarr" "0k2fhql1fan7dmxw0z1750ygw0h94m1igv3i0v4xj8r5zfy4ymix";
        };
        Transmission = {
          url = "https://transmission.s0.neet.dev";
          icon = papirus "transmission";
        };
      };
      shortcuts = {
        # The Jellyfin web UI wrapped with mpv and SDL: its TV mode takes the
        # gamepad Steam Input emulates directly, which a browser tab cannot
        Jellyfin = {
          command = "${jellyfinTv} --tv --fullscreen --platform xcb --scale-factor ${toString config.steam-tv.scale}";
          icon = "${pkgs.jellyfin-desktop}/share/icons/hicolor/scalable/apps/org.jellyfin.JellyfinDesktop.svg";
          layouts.triton = jellyfinLayout;
        };
        # Shows a laptop's screen streamed by Sunshine (machines/howl/tv-stream.nix)
        Moonlight = {
          command = "${pkgs.moonlight-qt}/bin/moonlight -platform xcb";
          # Moonlight sizes its own window and goes fullscreen when a stream starts
          fullscreen = false;
          icon = papirus "moonlight";
        };
        FreeTube = {
          command = "${lib.getExe pkgs.freetube} --ozone-platform=x11 --force-device-scale-factor=${toString config.steam-tv.scale}";
          controller = "desktop";
          icon = papirus "freetube";
        };
        RetroArch = {
          command = "${pkgs.retroarch.withCores (cores: with cores; [ dolphin parallel-n64 mupen64plus ])}/bin/retroarch --fullscreen";
          icon = papirus "retroarch";
        };
      };
      # hand-made entries that point at store paths long gone
      removeShortcuts = [
        "Jellyfin Media Player"
        "RetroArch"
        "Command and Conquer Generals Zero Hour"
      ];
    };

  # The TV box idles with Jellyfin open and nothing playing most of the day
  autosleep.enable = true;
  # Wake it from the LAN (deploys, remote access); the magic packet only
  # ever reaches it from the local network, it cannot cross the router
  networking.interfaces.enp13s0.wakeOnLan.enable = true;

  age.secrets.cris-hashed-pw.file = "${config.inputs.secrets}/cris-hashed-pw.age";
  users.users.cris = {
    isNormalUser = true;
    hashedPasswordFile = config.age.secrets.cris-hashed-pw.path;
    uid = 1001;
    packages = with pkgs; [
      maestral
      maestral-gui
    ] ++ config.users.users.googlebot.packages;
  };

  # Dr. John A. Zoidberg
  users.users.john = {
    isNormalUser = true;
    inherit (config.users.users.googlebot) hashedPasswordFile packages;
    uid = 1002;
    # Steam creates the Steam Frame dongle connection system-wide and
    # NetworkManager only skips the polkit password prompt for this group
    extraGroups = [ "networkmanager" ];
  };

  # Auto login into the Steam TV session in john zoidberg account
  services.displayManager.sddm.settings = {
    Autologin = {
      Session = "steam-tv";
      User = "john";
    };
  };

  environment.systemPackages = with pkgs; [
    config.services.xserver.desktopManager.kodi.package
    spotify
  ];

  # Command and Conquer Ports
  networking.firewall.allowedUDPPorts = [ 4321 27900 ];
  networking.firewall.allowedTCPPorts = [ 6667 28910 29900 29920 ];

  # The graphics card driving the TV must not power itself down. It does when
  # the TV looks unplugged for a moment (input switch, TV off), and a card
  # that is powered down never sees the TV come back: no picture until reboot.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x1002", ATTR{device}=="0x744c", ATTR{power/control}="on"
  '';

  services.ollama = {
    enable = true;
    package = pkgs.ollama-vulkan;
    host = "127.0.0.1";
  };
}
