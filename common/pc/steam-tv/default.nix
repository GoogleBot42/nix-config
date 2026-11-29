{ lib, config, pkgs, ... }:

let
  cfg = config.steam-tv;

  # Steam identifies a non-Steam shortcut by crc32(Exe + AppName) and keys the
  # controller layout and artwork on that id, so the Exe must be a path that
  # survives rebuilds: a fixed name under the system profile, never a store path.
  slug = name: lib.toLower (builtins.replaceStrings [ " " ] [ "-" ] name);
  launcherName = name: "steam-tv-${slug name}";
  launcherPath = name: "/run/current-system/sw/bin/${launcherName name}";

  # YouTube only serves its TV (Leanback) UI to TV user agents; a Chromecast
  # user agent on the real Chromium version is enough to get it.
  tvUserAgent = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${lib.versions.major cfg.browser.version}.0.0.0 Safari/537.36 CrKey/1.56.500000";

  # Each web app gets its own browser profile: Chromium is single-instance per
  # profile, so a shared one would hand the second app's URL to the first app's
  # process and make Steam think the second app exited at once. The basic
  # password store keeps Chromium off the keyring, which nothing unlocks in a
  # Steam session. X11 keeps the window under gamescope's Xwayland, where Steam
  # Input and the overlay work.
  mkWebAppLauncher = name: app: pkgs.writeShellScriptBin (launcherName name) ''
    exec ${lib.optionalString (!app.kiosk) "${fullscreen}/bin/steam-tv-fullscreen"} ${lib.getExe cfg.browser} \
      --ozone-platform=x11 \
      --user-data-dir="$HOME/.local/share/steam-tv/${slug name}" \
      --password-store=basic \
      --no-first-run \
      --no-default-browser-check \
      --hide-crash-restore-bubble \
      --autoplay-policy=no-user-gesture-required \
      --force-device-scale-factor=${toString cfg.scale} \
      ${if app.kiosk then "--kiosk" else "--start-maximized"} \
      ${lib.optionalString app.tvUserAgent "--user-agent=${lib.escapeShellArg tvUserAgent}"} \
      ${lib.escapeShellArgs app.extraArgs} \
      ${lib.escapeShellArg app.url}
  '';

  # gamescope letterboxes a window at the size the app asked for; a window
  # with the fullscreen state set gets the whole screen. Apps that never
  # ask for it get it set from outside once their window shows up.
  fullscreen = pkgs.writeShellScriptBin "steam-tv-fullscreen" ''
    "$@" &
    pid=$!
    wid=$(timeout 30 ${pkgs.xdotool}/bin/xdotool search --sync --onlyvisible --pid "$pid" 2>/dev/null | head -n1)
    if [ -n "$wid" ]; then
      ${pkgs.xdotool}/bin/xdotool windowstate --add FULLSCREEN "$wid"
    else
      echo "steam-tv: no window from pid $pid within 30s, leaving it as is" >&2
    fi
    wait "$pid"
  '';

  mkShortcutLauncher = name: app: pkgs.writeShellScriptBin (launcherName name) ''
    exec ${lib.optionalString app.fullscreen "${fullscreen}/bin/steam-tv-fullscreen"} ${app.command} "$@"
  '';

  launchers =
    lib.mapAttrsToList mkWebAppLauncher cfg.webApps
    ++ lib.mapAttrsToList mkShortcutLauncher cfg.shortcuts;

  mkArtwork = import ./artwork.nix { inherit pkgs lib; };

  shortcutEntries = lib.mapAttrsToList
    (name: app:
      let artwork = if app.icon == null then null else mkArtwork name app.icon;
      in {
        AppName = name;
        Exe = "\"${launcherPath name}\"";
        StartDir = "\"/run/current-system/sw/bin\"";
        icon = if artwork == null then "" else "${artwork}/icon.png";
        artwork = if artwork == null then null else "${artwork}";
        LaunchOptions = "";
        # Steam's per-app Steam Input switch stays at its default (2 = on):
        # the layout choice below is what changes what the app sees
        SteamInput = 2;
        Controller = app.controller;
        Layouts = lib.mapAttrs (_: path: "${path}") app.layouts;
      })
    (cfg.webApps // cfg.shortcuts);

  shortcutsJson = pkgs.writeText "steam-tv-shortcuts.json" (builtins.toJSON {
    shortcuts = shortcutEntries;
    remove = cfg.removeShortcuts;
    controllerTypes = cfg.controllerTypes;
    # interpolation, not toString: the files must be in the closure
    desktopLayouts = lib.mapAttrs (_: path: "${path}") cfg.desktopLayouts;
    desktopPresetAliases = cfg.desktopPresetAliases;
  });

  syncShortcuts = pkgs.writers.writePython3Bin "steam-tv-sync-shortcuts"
    {
      libraries = [ pkgs.python3Packages.vdf ];
      flakeIgnore = [ "E501" ];
    }
    (builtins.readFile ./sync-shortcuts.py);

  stateDir = "\${XDG_STATE_HOME:-$HOME/.local/state}/steam-tv";

  # Steam's power menu runs `steamos-session-select plasma` to switch to the
  # desktop and the desktop's "Return to Gaming Mode" entry runs
  # `steamos-session-select gamescope`; each records the wanted session and
  # ends the current one, and the session loop below starts the other.
  sessionSelect = pkgs.writeShellScriptBin "steamos-session-select" ''
    state="${stateDir}"
    mkdir -p "$state"
    case "''${1:-plasma}" in
      plasma|plasma-wayland-persistent|plasma-x11-persistent|desktop)
        echo desktop > "$state/next-session"
        exec steam -shutdown
        ;;
      gamescope)
        echo gamescope > "$state/next-session"
        exec ${pkgs.kdePackages.qttools}/bin/qdbus org.kde.Shutdown /Shutdown logout
        ;;
      *)
        echo "usage: steamos-session-select plasma|gamescope" >&2
        exit 1
        ;;
    esac
  '';

  # Steam exiting on its own ("Restart Steam", a crash) brings Steam back;
  # three quick exits in a row mean it cannot start, so the session ends and
  # the greeter takes over. Logging out of the desktop ends the session too,
  # which is how another user gets to the greeter on an auto-login machine.
  session = pkgs.writeShellScriptBin "steam-tv-session" ''
    state="${stateDir}"
    mkdir -p "$state"

    next=gamescope
    fast_exits=0
    while :; do
      rm -f "$state/next-session"
      started=$(date +%s)
      case "$next" in
        gamescope)
          # Before every start, through the system profile rather than store
          # paths: the running loop is whatever generation the login started
          # on, and "Restart Steam" must still pick up a redeployed app list.
          /run/current-system/sw/bin/steam-tv-sync-shortcuts /etc/steam-tv/shortcuts.json \
            || echo "steam-tv: shortcut sync failed, starting Steam anyway" >&2
          /run/current-system/sw/bin/steam-gamescope
          ;;
        desktop) ${cfg.desktopCommand} ;;
      esac
      requested=$(cat "$state/next-session" 2>/dev/null || true)
      case "$next:$requested" in
        gamescope:desktop)
          next=desktop
          ;;
        gamescope:*)
          if [ $(( $(date +%s) - started )) -lt 30 ]; then
            fast_exits=$((fast_exits + 1))
          else
            fast_exits=0
          fi
          if [ "$fast_exits" -ge 3 ]; then
            echo "steam-tv: Steam exited $fast_exits times in a row within 30s, giving up" >&2
            exit 1
          fi
          next=gamescope
          ;;
        desktop:gamescope)
          fast_exits=0
          next=gamescope
          ;;
        desktop:*)
          exit 0
          ;;
      esac
    done
  '';

  sessionPackage = (pkgs.writeTextDir "share/wayland-sessions/steam-tv.desktop" ''
    [Desktop Entry]
    Name=Steam TV
    Comment=Steam's fullscreen UI, with a desktop to switch to
    Exec=${session}/bin/steam-tv-session
    Type=Application
  '').overrideAttrs (_: {
    passthru.providedSessions = [ "steam-tv" ];
  });

  returnToGamingMode = pkgs.makeDesktopItem {
    name = "steam-tv-return-to-gaming-mode";
    desktopName = "Return to Gaming Mode";
    comment = "Leave the desktop and go back to Steam's fullscreen UI";
    exec = "steamos-session-select gamescope";
    icon = "steam";
    categories = [ "Game" "System" ];
  };

  webAppModule = { name, ... }: {
    options = {
      url = lib.mkOption {
        type = lib.types.str;
        description = "Page the app opens on.";
      };
      kiosk = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Run as a fullscreen kiosk with no browser UI; off gives a normal maximized browser window.";
      };
      tvUserAgent = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Identify as a Chromecast so sites serve their TV UI (YouTube needs this for youtube.com/tv).";
      };
      extraArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Extra browser command line flags.";
      };
      controller = controllerOption "desktop";
      layouts = layoutsOption;
      icon = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "SVG or PNG icon; Steam's library artwork is generated from it.";
      };
    };
  };

  # Steam Input hands an app an emulated gamepad unless a layout is chosen
  # for it; "desktop" picks Valve's Desktop Configuration preset, the mouse
  # and keyboard layout a browser needs.
  controllerOption = default: lib.mkOption {
    type = lib.types.enum [ "gamepad" "desktop" ];
    inherit default;
    description = "Layout Steam Input applies inside the app: Steam's gamepad default, or Valve's desktop (mouse and keyboard) preset. A `layouts` entry for the controller type wins over this.";
  };

  layoutsOption = lib.mkOption {
    type = lib.types.attrsOf lib.types.path;
    default = { };
    description = "Steam layout file per controller type for this app, for example built with steam-tv/layout.nix.";
  };

  shortcutModule = {
    options = {
      command = lib.mkOption {
        type = lib.types.str;
        description = "Command (with arguments) Steam runs for this shortcut.";
      };
      fullscreen = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Set the fullscreen state on the app's first window, for apps that do not go fullscreen themselves.";
      };
      controller = controllerOption "gamepad";
      layouts = layoutsOption;
      icon = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "SVG or PNG icon; Steam's library artwork is generated from it.";
      };
    };
  };
in
{
  options.steam-tv = {
    enable = lib.mkEnableOption "the Steam fullscreen UI as a login session with declared non-Steam apps";

    browser = lib.mkOption {
      type = lib.types.package;
      default = pkgs.chromium;
      defaultText = lib.literalExpression "pkgs.chromium";
      description = "Chromium-based browser that runs the web apps.";
    };

    scale = lib.mkOption {
      type = lib.types.numbers.positive;
      default = 1;
      example = 2;
      description = "UI scale factor for the web apps; 2 makes a 4K TV read like 1080p. Shortcuts pass their own flag, see the example machine config.";
    };

    desktopCommand = lib.mkOption {
      type = lib.types.str;
      default =
        if config.thisMachine.hasRole."media-center"
        then "${pkgs.kdePackages.plasma-workspace}/libexec/plasma-dbus-run-session-if-needed ${pkgs.kdePackages.plasma-bigscreen}/bin/plasma-bigscreen-wayland"
        else "${pkgs.kdePackages.plasma-workspace}/libexec/plasma-dbus-run-session-if-needed ${pkgs.kdePackages.plasma-workspace}/bin/startplasma-wayland";
      defaultText = "Plasma Bigscreen on media-center machines, Plasma otherwise";
      description = "Desktop session started by Steam's \"Switch to Desktop\".";
    };

    webApps = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule webAppModule);
      default = { };
      description = "Web apps shown in Steam's library, each in its own browser profile. The attribute name is the name Steam shows.";
    };

    shortcuts = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule shortcutModule);
      default = { };
      description = "Other programs shown in Steam's library. The attribute name is the name Steam shows.";
    };

    controllerTypes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "steamcontroller_gordon" "triton" "neptune" "xboxone" "xbox360" "ps4" "ps5" "generic" ];
      description = "Steam controller types the layout choice is written for (the suffix of Steam's configset_controller_*.vdf files).";
    };

    desktopLayouts = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = {
        # Valve ships the Steam Controller's desktop preset in the old
        # version-2 layout format, which the current client no longer applies
        # in full (the left pad's circular scroll went missing); this is the
        # same layout in today's format.
        steamcontroller_gordon = ./desktop_steamcontroller_gordon.vdf;
      };
      description = "Desktop layout file per controller type, used instead of Valve's controller_base/desktop_<type>.vdf preset.";
    };

    desktopPresetAliases = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {
        # Steam gives the 2026 Steam Controller the Deck's layouts
        triton = "neptune";
      };
      description = "Controller types that take Valve's desktop preset of another type.";
    };

    removeShortcuts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Names of shortcuts added by hand in Steam that the sync deletes from every account.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.programs.steam.gamescopeSession.enable;
        message = "steam-tv needs programs.steam.gamescopeSession.enable (it runs steam-gamescope)";
      }
      {
        assertion = lib.length (lib.attrNames (lib.intersectAttrs cfg.webApps cfg.shortcuts)) == 0;
        message = "steam-tv: a name cannot be both a web app and a shortcut";
      }
    ];

    services.displayManager.sessionPackages = [ sessionPackage ];

    environment.etc."steam-tv/shortcuts.json".source = shortcutsJson;

    environment.systemPackages = launchers ++ [
      session
      sessionSelect
      syncShortcuts
      returnToGamingMode
    ];
  };
}
