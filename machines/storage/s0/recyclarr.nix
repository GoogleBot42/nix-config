{ lib, pkgs, ... }:

# Recyclarr syncs the TRaSH Guides quality profiles, custom formats and size
# limits into Sonarr and Radarr, tilted towards smaller files of the same
# quality:
#
# - No remux qualities in any profile.
# - Size limits (MB per minute of runtime) reject releases far larger than
#   their resolution needs, and the minimums sit low enough to admit compact
#   HEVC encodes. Radarr keeps one set of limits for the whole instance, so
#   they apply to every profile there. Sonarr keeps them on each quality
#   profile, and recyclarr sets them only on the profiles it manages; they
#   are given per profile because the guide's own sizes for a profile take
#   precedence over instance-level ones.
# - HEVC is allowed at 720p/1080p and preferred over H.264 from an equally
#   ranked release group; the guide blocks it there. A release group's tier
#   still outweighs the codec, so an unknown group's re-encode never beats a
#   trusted group's release.
# - AV1 releases are not blocked.
# - Upgrades are off: the profiles rank what gets grabbed for something
#   missing, and never replace a file already in the library. With upgrades
#   on, a compact file from an unranked group is swapped for a larger one
#   from a ranked group.
#
# Recyclarr only creates and updates the profiles named here. Which profile a
# series or movie uses is chosen in the apps.
#
# This is a module for the servarr container, imported from media.nix: it
# reaches the apps on localhost and fetches the guides through the VPN. The
# container is ephemeral, so recyclarr's state (a clone of the guides and its
# id cache) is rebuilt after a container restart.

let
  # The apps generate their own API keys into their config.xml, which only
  # root and the app can read.
  apiKeyDir = "/run/servarr-api-keys";
  apiKeySources = {
    sonarr = "/var/lib/sonarr/.config/NzbDrone/config.xml";
    radarr = "/var/lib/radarr/.config/Radarr/config.xml";
  };

  size = name: min: preferred: max: { inherit name min preferred max; };

  # Both spellings of a streaming rip share one limit.
  web = resolution: min: preferred: max: [
    (size "WEBDL-${resolution}" min preferred max)
    (size "WEBRip-${resolution}" min preferred max)
  ];

  hevcBonus = 100;

  radarrProfiles = {
    hd = "d1d67249d3890e49bc12e275d989a7e9"; # HD Bluray + WEB
    uhd = "64fb5f9858489bdac2af690e27c8f42f"; # UHD Bluray + WEB
  };
  sonarrProfiles = {
    hd = "9d142234e45d6143785ac55f5a9e8dc9"; # WEB-1080p (Alternative)
    uhd = "dfa5eaae7894077ad6449169b6eb03e0"; # WEB-2160p (Alternative)
  };

  mkProfilesWith = extra: profiles: map
    (trash_id: {
      inherit trash_id;
      reset_unmatched_scores.enabled = true;
      upgrade.allowed = false;
    } // extra)
    (builtins.attrValues profiles);
  mkProfiles = mkProfilesWith { };

  sonarrSizes = {
    type = "series";
    qualities =
      [ (size "HDTV-720p" 5 20 45) ]
      ++ web "720p" 5 20 45
      ++ [
        (size "Bluray-720p" 5 30 60)
        (size "HDTV-1080p" 7 30 80)
      ]
      ++ web "1080p" 7 30 80
      ++ [ (size "Bluray-1080p" 7 45 100) ]
      ++ web "2160p" 20 100 190;
  };
in
{
  services.recyclarr = {
    enable = true;
    configuration = {
      radarr.radarr = {
        base_url = "http://localhost:7878";
        api_key._secret = "${apiKeyDir}/radarr";

        quality_definition = {
          type = "movie";
          qualities =
            web "720p" 8 25 45
            ++ [ (size "Bluray-720p" 8 40 60) ]
            ++ web "1080p" 10 40 90
            ++ [ (size "Bluray-1080p" 10 60 115) ]
            ++ web "2160p" 25 120 230
            ++ [ (size "Bluray-2160p" 25 150 300) ];
        };

        quality_profiles = mkProfiles radarrProfiles;

        custom_format_groups = {
          # [Optional] Golden Rule HD: blocks HEVC below 2160p.
          skip = [ "f8bf8eab4617f12dfdbd16303d8da245" ];
          add = [{
            trash_id = "a3ac6af01d78e4f21fcb75f601ac96df"; # [Unwanted] Unwanted Formats
            exclude = [ "cae4ca30163749b891686f95532519bd" ]; # AV1
          }];
        };

        custom_formats = [{
          trash_ids = [ "9170d55c319f4fe40da8711ba9d8050d" ]; # x265
          assign_scores_to = [{ trash_id = radarrProfiles.hd; score = hevcBonus; }];
        }];
      };

      sonarr.sonarr = {
        base_url = "http://localhost:8989";
        api_key._secret = "${apiKeyDir}/sonarr";

        quality_profiles = mkProfilesWith { quality_definition = sonarrSizes; } sonarrProfiles;

        custom_format_groups = {
          # [Optional] Golden Rule HD: blocks HEVC below 2160p.
          skip = [ "158188097a58d7687dee647e04af0da3" ];
          add = [{
            trash_id = "59c3af66780d08332fdc64e68297098f"; # [Unwanted] Unwanted Formats
            exclude = [ "15a05bc7c1a36e2b57fd628f8977e2fc" ]; # AV1
          }];
        };

        custom_formats = [{
          trash_ids = [ "c9eafd50846d299b862ca9bb6ea91950" ]; # x265
          assign_scores_to = [{ trash_id = sonarrProfiles.hd; score = hevcBonus; }];
        }];
      };
    };
  };

  systemd.services.servarr-api-keys = {
    description = "Extract the Sonarr and Radarr API keys for recyclarr";
    requiredBy = [ "recyclarr.service" ];
    before = [ "recyclarr.service" ];
    serviceConfig.Type = "oneshot";
    path = [ pkgs.coreutils pkgs.gnused ];
    script = ''
      set -euo pipefail
      umask 077
      mkdir -p ${apiKeyDir}
    '' + lib.concatStrings (lib.mapAttrsToList
      (app: source: ''
        key=$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' ${source})
        [ -n "$key" ] || { echo "no API key in ${source}" >&2; exit 1; }
        printf %s "$key" > ${apiKeyDir}/${app}
      '')
      apiKeySources);
  };

  systemd.services.recyclarr = {
    after = [ "sonarr.service" "radarr.service" ];
    wants = [ "sonarr.service" "radarr.service" ];
  };
}
