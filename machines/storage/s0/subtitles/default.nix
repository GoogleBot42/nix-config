{ lib, pkgs, ... }:

# Subtitles beyond what Bazarr does by itself:
#
# - subtitle-sync checks every external subtitle in the library against the
#   speech in its video with LAPSE and corrects the timing when LAPSE is
#   certain. Each file is checked once, so the first run covers the whole
#   library and later runs only what Bazarr has fetched since.
# - subtitle-generate transcribes recent videos that Bazarr found no English
#   subtitle for, with Subgen (whisper.cpp), into "<video>.subgen.en.srt".
#   Bazarr does not count a file with that name, so it keeps looking and the
#   generated file goes away once a provider subtitle arrives.
#   It is deliberately not Bazarr's Whisper provider: that would be searched
#   for every video on the wanted list, and transcription runs at about three
#   times real time on this CPU. The age window keeps it to new arrivals.
#
# large-v3 is the only Whisper model that translates, so foreign-language
# audio comes out as English too, though only roughly.
#
# This is a module for the servarr container, imported from media.nix, which
# also defines the `subtitles` user and mounts the two state directories.
#
# None of these programs is trusted with more than its task. Everything that
# opens a downloaded video or subtitle (LAPSE, ffmpeg, Subgen, whisper.cpp)
# runs without a network and without Bazarr's API key:
#
#   subtitle-wanted    Bazarr's API key, loopback    opens no media
#   subgen             no network                    sees no library, no state
#   subtitle-generate  no network (shares subgen's)  TV and Movies only
#   subtitle-sync      no network                    TV and Movies only

let
  mediaDir = "/data/samba/Public/Media";
  libraries = [ "${mediaDir}/TV" "${mediaDir}/Movies" ];

  bazarrUrl = "http://127.0.0.1:6767";
  subgenPort = 9000;
  wantedList = "/run/subtitle-wanted/wanted.json";

  # A video is left to Bazarr's subtitle providers for this long first.
  minAgeHours = 24;
  # Older videos are never transcribed.
  maxAgeDays = 30;

  whisperThreads = 12;
  syncThreads = 4;

  whisperModel = pkgs.fetchurl {
    url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-q5_0.bin";
    sha256 = "d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1";
  };

  # Subgen drops lines whisper produced where nobody speaks; this model is
  # how it tells.
  speechModel = pkgs.fetchurl {
    url = "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v5.1.2.bin";
    sha256 = "29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf";
  };

  script = name: libraries: pkgs.writers.writePython3Bin name
    {
      libraries = map (library: pkgs.python3Packages.${library}) libraries;
      flakeIgnore = [ "E501" ];
    }
    (builtins.readFile (./. + "/${name}.py"));

  subtitleSync = script "subtitle-sync" [ ];
  subtitleWanted = script "subtitle-wanted" [ "requests" "pyyaml" ];
  subtitleGenerate = script "subtitle-generate" [ "requests" ];

  sandbox = {
    NoNewPrivileges = true;
    CapabilityBoundingSet = "";
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectClock = true;
    ProtectControlGroups = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectProc = "invisible";
    LockPersonality = true;
    RemoveIPC = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" "~@privileged" ];
    SystemCallErrorNumber = "EPERM";
  };

  noNetwork = {
    PrivateNetwork = true;
    RestrictAddressFamilies = [ "AF_UNIX" ];
  };

  # The other services' state: private to them by ownership already, hidden
  # here as well.
  otherState = map (path: "-${path}") [
    "/var/lib/bazarr"
    "/var/lib/sonarr"
    "/var/lib/radarr"
    "/var/lib/lidarr"
    "/var/lib/private"
  ];

  # Of the media directory only the two libraries exist for the unit, and
  # they are writable. Files written there must stay writable by Bazarr and
  # Samba (see the permission model in media.nix).
  libraryWriter = {
    User = "subtitles";
    Group = "public_data";
    UMask = "0002";
    TemporaryFileSystem = "${mediaDir}:ro";
    BindPaths = libraries;
    InaccessiblePaths = otherState;
  };

  # Background work on a machine that serves video.
  lowPriority = {
    Nice = 15;
    IOSchedulingClass = "idle";
  };
in
{
  systemd.services.subtitle-sync = {
    description = "Correct subtitle timing in the media library";
    startAt = "*-*-* 03:30:00";
    path = [ pkgs.lapse ];
    environment.LAPSE_CACHE = "/var/cache/subtitle-sync";
    serviceConfig = sandbox // noNetwork // libraryWriter // lowPriority // {
      Type = "oneshot";
      ExecStart = "${subtitleSync}/bin/subtitle-sync /var/lib/subtitle-sync ${toString syncThreads} ${lib.escapeShellArgs libraries}";
      StateDirectory = "subtitle-sync";
      CacheDirectory = "subtitle-sync";
    };
  };

  systemd.services.subtitle-wanted = {
    description = "List the videos Bazarr lacks a subtitle for";
    after = [ "bazarr.service" ];
    serviceConfig = sandbox // {
      Type = "oneshot";
      ExecStart = "${subtitleWanted}/bin/subtitle-wanted ${bazarrUrl} %d/bazarr-config ${wantedList}";
      # Bazarr's API key lives in its own configuration file.
      LoadCredential = "bazarr-config:/var/lib/bazarr/config/config.yaml";
      # The list is left for subtitle-generate, which runs as the same user.
      User = "subtitles";
      Group = "public_data";
      RuntimeDirectory = "subtitle-wanted";
      RuntimeDirectoryMode = "0750";
      RuntimeDirectoryPreserve = true;
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
      InaccessiblePaths = otherState ++ [ mediaDir ];
    };
  };

  # Runs only while subtitle-generate needs it.
  systemd.services.subgen = {
    description = "Subgen speech-to-subtitle server";
    unitConfig.StopWhenUnneeded = true;
    environment = {
      WEBHOOKPORT = toString subgenPort;
      WHISPER_MODEL = "large-v3-q5_0";
      WHISPER_CPP_MODEL = whisperModel;
      WHISPER_CPP_VAD_MODEL = speechModel;
      WHISPER_CPP_DEVICE = "cpu";
      TRANSCRIBE_DEVICE = "cpu";
      WHISPER_THREADS = toString whisperThreads;
      CONCURRENT_TRANSCRIPTIONS = "1";
      MODEL_PATH = "/run/subgen";
      DEBUG = "False";
      HF_HUB_OFFLINE = "1";
    };
    serviceConfig = sandbox // lowPriority // {
      ExecStart = "${pkgs.subgen}/bin/subgen";
      DynamicUser = true;
      RuntimeDirectory = "subgen";
      WorkingDirectory = "/run/subgen";
      # Its own loopback, which subtitle-generate joins. The audio arrives
      # over that; the models are in the store.
      PrivateNetwork = true;
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
      InaccessiblePaths = [ mediaDir "/var/lib" ];
    };
  };

  systemd.services.subtitle-generate = {
    description = "Generate subtitles for new videos Bazarr found none for";
    startAt = "hourly";
    requires = [ "subgen.service" "subtitle-wanted.service" ];
    after = [ "subgen.service" "subtitle-wanted.service" ];
    unitConfig.JoinsNamespaceOf = "subgen.service";
    path = [ pkgs.ffmpeg ];
    serviceConfig = sandbox // libraryWriter // lowPriority // {
      Type = "oneshot";
      ExecStart = lib.concatStringsSep " " [
        "${subtitleGenerate}/bin/subtitle-generate"
        wantedList
        "http://127.0.0.1:${toString subgenPort}"
        "/var/lib/subtitle-generate"
        "/var/cache/subtitle-generate"
        (toString minAgeHours)
        (toString maxAgeDays)
      ];
      StateDirectory = "subtitle-generate";
      CacheDirectory = "subtitle-generate";
      PrivateNetwork = true;
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
    };
  };
}
