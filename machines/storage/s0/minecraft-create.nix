{ config, pkgs, ... }:

let
  stateDir = "/var/lib/minecraft-create";
  minecraftUser = "minecraft-create";
  minecraftGroup = "minecraft-create";
  minecraftUid = config.ids.uids.${minecraftUser};
  minecraftGid = config.ids.gids.${minecraftGroup};
  curseForgeApiKey = config.age.secrets.minecraft-create-curseforge-api-key.path;
  packZip = ./minecraft/create-chronicles-industrial-landscapes-no-magic-0.1.zip;
in
{
  ids.uids.${minecraftUser} = 993;
  ids.gids.${minecraftGroup} = 993;

  users.groups.${minecraftGroup}.gid = minecraftGid;
  users.users.${minecraftUser} = {
    isSystemUser = true;
    group = minecraftGroup;
    uid = minecraftUid;
  };

  age.secrets.minecraft-create-curseforge-api-key = {
    file = "${config.inputs.secrets}/minecraft-create-curseforge-api-key.age";
    owner = minecraftUser;
    group = minecraftGroup;
    mode = "0400";
  };

  virtualisation.podman.enable = true;
  virtualisation.oci-containers.backend = "podman";
  virtualisation.docker.enable = false;

  virtualisation.oci-containers.containers.minecraft-create = {
    image = "docker.io/itzg/minecraft-server:java21";
    autoStart = true;
    ports = [ "25565:25565/tcp" ];
    volumes = [
      "${stateDir}:/data"
      "${packZip}:/modpacks/create-industrial-landscapes.zip:ro"
      "${curseForgeApiKey}:/run/secrets/curseforge-api-key:ro"
    ];
    environment = {
      EULA = "TRUE";
      TYPE = "AUTO_CURSEFORGE";
      CF_SLUG = "custom";
      CF_MODPACK_ZIP = "/modpacks/create-industrial-landscapes.zip";
      CF_API_KEY_FILE = "/run/secrets/curseforge-api-key";
      UID = toString minecraftUid;
      GID = toString minecraftGid;
      MEMORY = "16G";
      USE_MEOWICE_FLAGS = "TRUE";
      MOTD = "Cogworks Beneath Painted Skies";
      DIFFICULTY = "normal";
      MODE = "survival";
      ONLINE_MODE = "TRUE";
      ALLOW_FLIGHT = "TRUE";
      OPS = "googlebot42";
      EXISTING_OPS_FILE = "MERGE";
      OP_PERMISSION_LEVEL = "4";
      MAX_TICK_TIME = "180000";
      VIEW_DISTANCE = "12";
      SIMULATION_DISTANCE = "8";
      ENABLE_WHITELIST = "FALSE";
    };
    extraOptions = [
      # The image defaults to running as uid 1000; force it to run as the
      # host user that owns the state dir and can read the agenix secret.
      "--user=${toString minecraftUid}:${toString minecraftGid}"
      "--pull=missing"
      "--memory=20g"
      "--ulimit=nofile=1048576:1048576"
      "--stop-timeout=120"
    ];
  };

  networking.firewall.allowedTCPPorts = [ 25565 ];

  systemd.tmpfiles.rules = [
    "d ${stateDir} 0755 ${minecraftUser} ${minecraftGroup} - -"
    # Existing data may be owned by uid 1000 from when the container ran as
    # the image's default user; recursively fix ownership.
    "Z ${stateDir} - ${minecraftUser} ${minecraftGroup} - -"
  ];

  systemd.services.podman-minecraft-create = {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig.ExecStartPre = "${pkgs.coreutils}/bin/test -s ${curseForgeApiKey}";
  };

  backup.group.minecraft-create.paths = [ "${stateDir}/world" ];
}
