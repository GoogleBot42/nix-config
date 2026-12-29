let
  lib = (import <nixpkgs> { }).lib;
  ageKeys = (import ../common/machine-info/moduleless.nix { }).machines.age;

  # add userkeys to all roles so that I can r/w the secrets from my personal computers
  roles = lib.mapAttrs (role: hosts: hosts ++ ageKeys.userKeys) ageKeys.hostKeysByRole;

  # nobody is using this secret but I still need to be able to r/w it
  nobody = ageKeys.userKeys;

  # For secrets that all machines need to know
  everyone = lib.unique (roles.personal ++ roles.server);
in

with roles;

# Two roles sharing a secret would otherwise list the operator twice.
lib.mapAttrs (_: secret: secret // { publicKeys = lib.unique secret.publicKeys; })
{
  # email
  "hashed-email-pw.age".publicKeys = email-server;
  "cris-hashed-email-pw.age".publicKeys = email-server;
  "sasl_relay_passwd.age".publicKeys = email-server;
  "hashed-robots-email-pw.age".publicKeys = email-server;
  "hashed-agent-email-pw.age".publicKeys = email-server;
  "robots-email-pw.age".publicKeys = gitea ++ outline;

  # attic binary cache
  "atticd-credentials.age".publicKeys = binary-cache;
  "attic-netrc.age".publicKeys = everyone;

  # vpn
  "pia-login.age".publicKeys = pia;

  # cloud
  "nextcloud-pw.age".publicKeys = nextcloud;
  "whiteboard-server-jwt-secret.age".publicKeys = nextcloud;
  "smb-secrets.age".publicKeys = personal ++ media-center;

  # services
  "wolframalpha.age".publicKeys = dailybot;
  "mal-client-id.age".publicKeys = dailybot;
  "linkwarden-environment.age".publicKeys = linkwarden;

  # backups
  "backblaze-s3-backups.age".publicKeys = everyone;
  "restic-password.age".publicKeys = everyone;

  # fleet metrics (Grafana)
  "grafana-admin-password.age".publicKeys = metrics;
  "grafana-secret-key.age".publicKeys = metrics;
  "grafana-renderer-env.age".publicKeys = metrics;

  # ntfy alerts
  "ntfy-token.age".publicKeys = everyone;

  # gitea actions runner
  "gitea-actions-runner-token.age".publicKeys = gitea-actions-runner;

  # Minecraft Create server
  "minecraft-create-curseforge-api-key.age".publicKeys = minecraft-create;

  # Hermes agent
  "hermes-env.age".publicKeys = personal;
  "hermes-dashboard-env.age".publicKeys = personal;
  "hindsight-control-plane-access-key.age".publicKeys = personal;
  "agent-email-pw.age".publicKeys = personal;

  # llama.cpp API on fry, for every machine with a service that calls it
  "llama-api-key.age".publicKeys = everyone;

  # For ACME DNS Challenge
  "digitalocean-dns-credentials.age".publicKeys = dns-challenge;

  # Frigate (DVR)
  "frigate-credentials.age".publicKeys = frigate;

  # zigbee2mqtt secrets
  "zigbee2mqtt.yaml.age".publicKeys = zigbee;

  # MQTT broker accounts, one per client
  "mqtt-password-zigbee2mqtt.age".publicKeys = zigbee;
  "mqtt-password-frigate.age".publicKeys = zigbee;
  "mqtt-password-home-assistant.age".publicKeys = zigbee;
  "mqtt-password-valetudo.age".publicKeys = zigbee;
  "mqtt-password-opensleep.age".publicKeys = zigbee;

  # Login password hashes
  "googlebot-hashed-pw.age".publicKeys = everyone;
  "cris-hashed-pw.age".publicKeys = media-center;

  # Pairing key for the LG TV's control API (tv-volume on zoidberg)
  "lg-tv-client-key.age".publicKeys = media-center;

  # Publish password of the phone screen relay on zoidberg, as a MediaMTX
  # environment file: MTX_AUTHINTERNALUSERS_0_PASS=<password>
  "phone-screen-relay-env.age".publicKeys = media-center;
}
