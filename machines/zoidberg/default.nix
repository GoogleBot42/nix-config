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
  steam-tv = {
    enable = true;
    webApps = {
      Chromium = {
        url = "https://duckduckgo.com";
        kiosk = false;
      };
      YouTube = {
        url = "https://www.youtube.com/tv";
        tvUserAgent = true;
      };
      Jellyfin.url = "https://jellyfin.s0.neet.dev";
      Sonarr.url = "https://sonarr.s0.neet.dev";
      Radarr.url = "https://radarr.s0.neet.dev";
      Transmission.url = "https://transmission.s0.neet.dev";
    };
    shortcuts.FreeTube.command = "${lib.getExe pkgs.freetube} --ozone-platform=x11";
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
