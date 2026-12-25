{ config, lib, pkgs, ... }:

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

let
  mediaDir = "/data/samba/Public/Media";
  libraries = [ "${mediaDir}/TV" "${mediaDir}/Movies" ];

  bazarrUrl = "http://servarr.containers:6767";
  subgenPort = 9000;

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

  subtitleSync = pkgs.writers.writePython3Bin "subtitle-sync"
    { flakeIgnore = [ "E501" ]; }
    (builtins.readFile ./subtitle-sync.py);

  subtitleGenerate = pkgs.writers.writePython3Bin "subtitle-generate"
    {
      libraries = with pkgs.python3Packages; [ requests pyyaml ];
      flakeIgnore = [ "E501" ];
    }
    (builtins.readFile ./subtitle-generate.py);

  # Subtitles written into the library must stay writable by Bazarr and Samba
  # (see the permission model in media.nix).
  libraryWriter = {
    User = "subtitles";
    Group = "public_data";
    UMask = "0002";
  };

  # Both jobs are background work on a machine that serves video.
  lowPriority = {
    Nice = 15;
    CPUWeight = 20;
    IOSchedulingClass = "idle";
  };
in
{
  systemd.services.subtitle-sync = {
    description = "Correct subtitle timing in the media library";
    startAt = "*-*-* 03:30:00";
    unitConfig.RequiresMountsFor = [ mediaDir ];
    path = [ pkgs.lapse ];
    environment.LAPSE_CACHE = "/var/cache/subtitle-sync";
    serviceConfig = lowPriority // libraryWriter // {
      Type = "oneshot";
      ExecStart = "${subtitleSync}/bin/subtitle-sync /var/lib/subtitle-sync ${toString syncThreads} ${lib.escapeShellArgs libraries}";
      StateDirectory = "subtitle-sync";
      CacheDirectory = "subtitle-sync";
    };
  };

  users.users.subtitles = {
    isSystemUser = true;
    group = "public_data";
  };

  # Which subtitles were changed or generated, and the originals of the
  # changed ones.
  backup.group."servarr".paths = [ "/var/lib/subtitle-sync" "/var/lib/subtitle-generate" ];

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
      MODEL_PATH = "/var/lib/subgen";
      DEBUG = "False";
      HF_HUB_OFFLINE = "1";
    };
    serviceConfig = lowPriority // {
      ExecStart = "${pkgs.subgen}/bin/subgen";
      DynamicUser = true;
      StateDirectory = "subgen";
      WorkingDirectory = "/var/lib/subgen";
      # Everything it needs is in the store; it only talks to subtitle-generate.
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
    };
  };

  systemd.services.subtitle-generate = {
    description = "Generate subtitles for new videos Bazarr found none for";
    startAt = "hourly";
    requires = [ "subgen.service" ];
    after = [ "subgen.service" "container@servarr.service" ];
    unitConfig.RequiresMountsFor = [ mediaDir ];
    path = [ pkgs.ffmpeg ];
    serviceConfig = lowPriority // libraryWriter // {
      Type = "oneshot";
      ExecStart = lib.concatStringsSep " " [
        "${subtitleGenerate}/bin/subtitle-generate"
        bazarrUrl
        "%d/bazarr-config"
        "http://127.0.0.1:${toString subgenPort}"
        "/var/lib/subtitle-generate"
        "/var/cache/subtitle-generate"
        (toString minAgeHours)
        (toString maxAgeDays)
      ];
      # Bazarr's API key lives in its own configuration file.
      LoadCredential = "bazarr-config:/var/lib/bazarr/config/config.yaml";
      StateDirectory = "subtitle-generate";
      CacheDirectory = "subtitle-generate";
    };
  };
}
