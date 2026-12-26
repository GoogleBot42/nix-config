{ config, lib, pkgs, ... }:

# TheTVDB as an episode metadata source for Jellyfin's TV library. Sonarr
# numbers episodes the way TVDB does, so TMDb alone cannot find the episodes of
# shows the two sites split into seasons differently.
#
# Jellyfin keeps plugins and library options as mutable state, so both are put
# in place before every start: changes made in the dashboard to this plugin's
# version or to the episode metadata sources last until the next restart.
# Everything else in the library options stays under the dashboard's control.

let
  cfg = config.services.jellyfin;

  # Jellyfin only loads a plugin whose targetAbi (in its meta.json) is no newer
  # than the server, and a new server major can need a new plugin release:
  # https://repo.jellyfin.org/files/plugin/manifest.json
  version = "24.0.0.0";
  src = pkgs.fetchzip {
    url = "https://repo.jellyfin.org/files/plugin/thetvdb/thetvdb_${version}.zip";
    hash = "sha256-nSidMGw+gkILzPVBvgiIYraC+9QuRj70epr5jKstybY=";
    stripRoot = false;
  };
  # The server's plugin updater would otherwise replace the pinned version.
  plugin = pkgs.runCommand "jellyfin-plugin-tvdb-${version}" { nativeBuildInputs = [ pkgs.jq ]; } ''
    mkdir $out
    cp ${src}/*.dll $out/
    jq '.autoUpdate = false' ${src}/meta.json > $out/meta.json
  '';

  # In order of preference. OMDb stays below TVDB because it returns titles of
  # unrelated episodes for some long-running shows.
  episodeFetchers = [ "TheMovieDb" "TheTVDB" "The Open Movie Database" ];

  setFetchers = list: ''-d "$episode/${list}/string" '' + lib.concatMapStringsSep " "
    (name: ''-s "$episode/${list}" -t elem -n string -v ${lib.escapeShellArg name}'')
    episodeFetchers;
in
{
  systemd.services.jellyfin.preStart = ''
    plugins=${cfg.dataDir}/plugins
    mkdir -p "$plugins"
    rm -rf "$plugins"/TheTVDB_*
    # Jellyfin writes the plugin's status into its meta.json.
    cp -r --no-preserve=mode ${plugin} "$plugins/TheTVDB_${version}"

    # Absent until the library has been created in the dashboard.
    options=${cfg.dataDir}/root/default/Shows/options.xml
    episode="//TypeOptions[Type='Episode']"
    if [ -e "$options" ]; then
      if ${lib.getExe pkgs.xmlstarlet} ed \
        ${setFetchers "MetadataFetchers"} \
        ${setFetchers "MetadataFetcherOrder"} \
        "$options" > "$options.new"; then
        mv "$options.new" "$options"
      else
        echo "could not set the episode metadata sources in $options" >&2
        rm -f "$options.new"
      fi
    fi
  '';
}
