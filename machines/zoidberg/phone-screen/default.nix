{ config, pkgs, ... }:

# A phone's screen on the TV. The phone runs ScreenStream (F-Droid) in RTSP
# client mode and publishes its screen and sound to the relay here; the
# "Phone Screen" entry in Steam plays the relay's stream with mpv.
#
# The phone connects to this machine and not the other way round because only
# this machine has a fixed address: a phone that randomises its MAC address
# cannot hold a pinned lease.
#
# Phone side: stream mode RTSP, client mode, RTSP protocol TCP, server address
# rtsp://zoidberg.lan:8554/phone (machines/leela/networking.nix pins the name),
# user "phone", password from `make view-secret phone-screen-relay-env.age`.

let
  port = 8554;
  path = "phone";
  lanInterface = "enp13s0";

  player = pkgs.writeShellScript "phone-screen" ''
    exec ${pkgs.mpv}/bin/mpv \
      --no-config \
      --fullscreen \
      --idle=yes \
      --force-window=immediate \
      --profile=low-latency \
      --rtsp-transport=tcp \
      --no-osc \
      --osd-font-size=40 \
      --script=${./wait-for-stream.lua} \
      --script-opts=phone-url=rtsp://127.0.0.1:${toString port}/${path},phone-publish=rtsp://zoidberg.lan:${toString port}/${path},phone-inhibit=${pkgs.systemd}/bin/systemd-inhibit
  '';
in
{
  services.mediamtx = {
    enable = true;
    settings = {
      rtspAddress = ":${toString port}";
      # TCP only: one port to open, and no smeared picture when Wi-Fi drops
      # packets
      rtspTransports = [ "tcp" ];
      rtmp = false;
      hls = false;
      webrtc = false;
      srt = false;
      moq = false;
      # Publishing takes the password; only this machine may watch. The
      # password is not here: the secret sets MTX_AUTHINTERNALUSERS_0_PASS,
      # which MediaMTX applies to the first entry of this list.
      authInternalUsers = [
        {
          user = "phone";
          permissions = [{ action = "publish"; inherit path; }];
        }
        {
          user = "any";
          ips = [ "127.0.0.1" "::1" ];
          permissions = [{ action = "read"; inherit path; }];
        }
      ];
      paths.${path}.source = "publisher";
    };
  };

  age.secrets.phone-screen-relay-env.file = "${config.inputs.secrets}/phone-screen-relay-env.age";
  systemd.services.mediamtx.serviceConfig.EnvironmentFile = config.age.secrets.phone-screen-relay-env.path;

  networking.firewall.interfaces.${lanInterface}.allowedTCPPorts = [ port ];

  steam-tv.shortcuts."Phone Screen" = {
    command = "${player}";
    # mpv goes fullscreen itself
    fullscreen = false;
    icon = "${pkgs.papirus-icon-theme}/share/icons/Papirus/128x128/apps/guiscrcpy.svg";
  };
}
