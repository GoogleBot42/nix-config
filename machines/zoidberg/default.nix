{ config, lib, pkgs, ... }:

{
  imports = [
    ./hardware-configuration.nix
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
          command = "${pkgs.jellyfin-desktop}/bin/jellyfin-desktop --tv --fullscreen --platform xcb --scale-factor ${toString config.steam-tv.scale}";
          icon = "${pkgs.jellyfin-desktop}/share/icons/hicolor/scalable/apps/org.jellyfin.JellyfinDesktop.svg";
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

  users.users.cris = {
    isNormalUser = true;
    hashedPassword = "$y$j9T$LMGwHVauFWAcAyWSSmcuS/$BQpDyjDHZZbvj54.ijvNb03tr7IgX9wcjYCuCxjSqf6";
    uid = 1001;
    packages = with pkgs; [
      maestral
      maestral-gui
    ] ++ config.users.users.googlebot.packages;
  };

  # Dr. John A. Zoidberg
  users.users.john = {
    isNormalUser = true;
    inherit (config.users.users.googlebot) hashedPassword packages;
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

  services.ollama = {
    enable = true;
    package = pkgs.ollama-vulkan;
    host = "127.0.0.1";
  };
}
