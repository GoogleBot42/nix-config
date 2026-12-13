{ config, lib, pkgs, utils, ... }:

let
  mqttClients = [
    "zigbee2mqtt"
    "frigate"
    "home-assistant"
    "valetudo"
    "opensleep"
  ];
in
{
  services.esphome.enable = true;
  # nixpkgs' esphome module still launches the built-in dashboard, which
  # ESPHome removed in favour of Device Builder. Replace only the command so
  # the module's user, state dir, environment, and hardening stay in effect.
  systemd.services.esphome.serviceConfig.ExecStart = lib.mkForce (utils.escapeSystemdExecArgs [
    (lib.getExe pkgs.esphome-device-builder)
    "--host"
    config.services.esphome.address
    "--port"
    (toString config.services.esphome.port)
    # No remote-build peers; keep the peer-link receiver off the LAN.
    "--remote-build-host"
    "localhost"
    "/var/lib/esphome"
  ]);

  # One broker account per client, so a single device's password can be
  # changed or revoked without touching the others. Each
  # mqtt-password-<client> secret holds that client's clear-text password;
  # Zigbee2MQTT and Frigate carry a second copy of theirs in the format they
  # read (zigbee2mqtt.yaml, frigate-credentials), the other clients keep it in
  # their own settings outside this repo.
  services.mosquitto = {
    enable = true;
    listeners = [
      {
        users = (lib.genAttrs mqttClients (client: {
          acl = [ "readwrite #" ];
          passwordFile = config.age.secrets."mqtt-password-${client}".path;
        })) // {
          root = {
            acl = [ "readwrite #" ];
            hashedPassword = "$7$101$8+QnkTzCdGizaKqq$lpU4o84n6D/1uwfA9pZDVExr1NDm1D/8tNla2tE9J9HdUqkvu192yYfiySY1MFqVNgUKgWEFu5P1bUKqRnzbUw==";
          };
        };
      }
    ];
  };
  # The password file mosquitto reads is built from the secrets at start.
  systemd.services.mosquitto.restartTriggers = map
    (client: builtins.hashFile "sha256" config.age.secrets."mqtt-password-${client}".file)
    mqttClients;
  networking.firewall.allowedTCPPorts = [
    # mqtt
    1883

    # Must be exposed so some local devices (such as HA voice preview) can pair with home assistant
    config.services.home-assistant.config.http.server_port

    # Music assistant (must be exposed so local devices can fetch the audio stream from it)
    8095
    8097

    # Music assistant: Spotify Connect zeroconf discovery (one per librespot
    # instance). Each of these MUST match the "Zeroconf port" set on the
    # corresponding Spotify Connect provider instance in the MA UI (the option
    # added by patches/music-assistant-zeroconf-port.patch, which pins
    # go-librespot's otherwise-random zeroconf_port). Pinning + opening the port
    # is what stops the firewall's logRefusedConnections dmesg spam; if the
    # ports here and the provider config drift apart, the spam returns.
    44200
    44201
  ];

  services.zigbee2mqtt = {
    enable = true;
    settings = {
      permit_join = false;
      serial = {
        adapter = "ember";
        port = "/dev/serial/by-id/usb-ITEAD_SONOFF_Zigbee_3.0_USB_Dongle_Plus_V2_20230830181018-if00";
      };
      mqtt = {
        server = "mqtt://localhost:1883";
        user = "zigbee2mqtt";
        password = "!/run/agenix/zigbee2mqtt.yaml mqtt_password";
      };
      frontend = {
        host = "localhost";
        port = 55834;
      };
      advanced = {
        # Frame-level ASH logging stays on until the coordinator faults
        # (ASH_NCP_FATAL_ERROR, ERROR_EXCEEDED_MAXIMUM_ACK_TIMEOUT_COUNT) are
        # understood: the counters show the host's ACKs not reaching the
        # coordinator, and only per-frame timestamps can tell a stalled
        # process from a blocked serial transmit path.
        log_namespaced_levels = {
          "zh:ember:uart:ash" = "debug";
        };
      };
    };
  };
  age.secrets = {
    "zigbee2mqtt.yaml" = {
      file = "${config.inputs.secrets}/zigbee2mqtt.yaml.age";
      owner = "zigbee2mqtt";
    };
  } // lib.genAttrs (map (client: "mqtt-password-${client}") mqttClients) (name: {
    file = "${config.inputs.secrets}/${name}.age";
  });
  systemd.services.zigbee2mqtt.restartTriggers = [
    (builtins.hashFile "sha256" config.age.secrets."zigbee2mqtt.yaml".file)
  ];

  # The network keys, device database, devices/groups and state are a few
  # hundred KB; the rest of the directory is logs. configuration.yaml is
  # rendered from `settings` at every start and must not be restored.
  backup.group."zigbee2mqtt" = {
    paths = [ config.services.zigbee2mqtt.dataDir ];
    exclude = [ "log" "configuration.yaml" ];
  };

  # UI-managed automations, blueprints and .storage (entity registry, auth,
  # integrations). configuration.yaml is a symlink to the Nix-rendered file
  # and stays out; the recorder database is history only and dwarfs the
  # rest; caches and TTS audio are regenerated.
  backup.group."home-assistant" = {
    paths = [ config.services.home-assistant.configDir ];
    exclude = [ "configuration.yaml" "home-assistant_v2.db*" ".cache" "tts" "deps" "home-assistant.log*" ];
  };

  services.home-assistant = {
    enable = true;
    extraComponents = [
      "default_config"
      "rest_command"
      "esphome"
      "met"
      "radio_browser"
      "wled"
      "mqtt"
      "apple_tv" # why is this even needed? I get `ModuleNotFoundError: No module named 'pyatv'` errors otherwise for some reason.
      "unifi"
      "digital_ocean"
      "downloader"
      "mailgun"
      "minecraft_server"
      "mullvad"
      "nextcloud"
      "ollama"
      "openweathermap"
      "jellyfin"
      "transmission"
      "radarr"
      "sonarr"
      "syncthing"
      "tailscale"
      "weather"
      "whois"
      "youtube"
      "homekit_controller"
      "zha"
      "bluetooth"
      "whisper"
      "piper"
      "wyoming"
      "tts"
      "music_assistant"
      "openai_conversation"
    ];
    config = {
      # Includes dependencies for a basic setup
      # https://www.home-assistant.io/integrations/default_config/
      default_config = { };

      homeassistant = {
        external_url = "https://ha.s0.neet.dev";
        internal_url = "http://192.168.1.2:${toString config.services.home-assistant.config.http.server_port}";
      };

      # Enable reverse proxy support
      http = {
        # nixpkgs' home-assistant module no longer declares a server_port
        # option with a default; set it explicitly since the firewall and
        # nginx config reference it.
        server_port = 8123;
        use_x_forwarded_for = true;
        trusted_proxies = [
          "127.0.0.1"
          "::1"
        ];
      };

      "automation manual" = [
      ];
      # Allow using automations generated from the UI
      "automation ui" = "!include automations.yaml";

      "rest_command" = {
        json_post_request = {
          url = "{{ url }}";
          method = "POST";
          content_type = "application/json";
          payload = "{{ payload | default('{}') }}";
        };
      };
    };
  };

  services.wyoming.faster-whisper.servers."hass" = {
    enable = true;
    uri = "tcp://0.0.0.0:45785";
    model = "distil-small.en";
    language = "en";
  };

  services.wyoming.piper.servers."hass" = {
    enable = true;
    uri = "tcp://0.0.0.0:45786";
    voice = "en_US-joe-medium";
  };

  services.music-assistant = {
    enable = true;
    providers = [
      "hass"
      "hass_players"
      "jellyfin"
      "radiobrowser"
      "spotify"
    ];
  };
  networking.hosts = {
    # Workaround for broken spotify api integration
    # https://github.com/librespot-org/librespot/issues/1527#issuecomment-3167094158
    "0.0.0.0" = [ "apresolve.spotify.com" ];
  };
}
