{ config, pkgs, lib, ... }:

# Services migrate here from ponyo in phases (phase 2: low-risk web services).
# Remaining on ponyo until later phases: nextcloud, matrix, gitea, mailserver.
#
# system.stateVersion is deliberately NOT set here: common/default.nix pins it
# fleet-wide to "23.11" (a plain, non-mkDefault assignment that every machine —
# ponyo, s0, etc. — inherits). Overriding it for kif alone would both conflict
# with that assignment and desync kif from the fleet it is inheriting services
# from. Keeping the fleet value is the correct choice for these migrations.

{
  imports = [
    ./hardware-configuration.nix
    ./disko.nix
  ];

  # proxied web services
  services.nginx.enable = true;

  # email server
  mailserver.enable = true;

  # nextcloud
  services.nextcloud.enable = true;

  # Explicit version required: the module default follows stateVersion (23.11
  # fleet-wide -> postgres 15).
  services.postgresql.package = pkgs.postgresql_17;

  # git
  services.gitea = {
    enable = true;
    hostname = "git.neet.dev";
    # Cloud Claude agents join the tailnet as tag:claude and act as this user.
    tailscaleTagUsers.claude = "agent";
    settings = {
      "repository.upload".FILE_MAX_SIZE = 1024;
      attachment.MAX_SIZE = 1024;
    };
  };

  # matrix home server
  services.matrix = {
    enable = true;
    host = "neet.space";
    publicFederation = false;
    enable_registration = false;
    element-web = {
      enable = true;
      host = "chat.neet.space";
    };
    jitsi-meet = {
      enable = false; # disabled until vulnerable libolm dependency is removed/fixed
      host = "meet.neet.space";
    };
    turn = {
      host = "turn.neet.space";
      useACMEHost = "neet.space";
      openFirewall = false;
      secret = "a8369a0e96922abf72494bb888c85831b";
    };
  };

  # Tailscale-only nginx virtual hosts bind to kif's stable tailnet address.
  services.nginx.tailscaleListenAddress = "100.89.83.99";
  # Put every tailnet-only vhost behind nginx-auth so narrowly scoped tags
  # (tag:claude) reach only the vhosts that admit them.
  services.nginx.tailscaleAuth.enable = true;

  # IRC
  services.thelounge = {
    enable = true;
    port = 9000;
    fileUploadBaseUrl = "https://files.neet.cloud/irc/";
    host = "irc.neet.dev";
    fileHost = {
      host = "files.neet.cloud";
      path = "/irc";
    };
  };

  # IRC bot
  services.drastikbot = {
    enable = true;
    wolframAppIdFile = "/run/agenix/wolframalpha";
    malClientIdFile = config.age.secrets.mal-client-id.path;
  };
  age.secrets.mal-client-id = {
    file = "${config.inputs.secrets}/mal-client-id.age";
    owner = config.services.drastikbot.user;
  };
  age.secrets.wolframalpha = {
    file = "${config.inputs.secrets}/wolframalpha.age";
    owner = config.services.drastikbot.user;
  };
  backup.group."dailybot".paths = [
    config.services.drastikbot.dataDir
  ];

  # TODO replace with a proper file hosting service
  services.nginx.virtualHosts."tmp.neet.dev" = {
    useACMEHost = "neet.dev";
    forceSSL = true;
    root = "/var/www/tmp";
  };

  # pgs static site hosting
  services.pgs = {
    enable = true;
    domain = "sites.neet.dev";
    sshHost = config.services.nginx.tailscaleListenAddress;
    maxSize = 1024 * 1024 * 1024;
    maxAssetSize = 100 * 1024 * 1024;
    initialUsers.jeremy = config.machines.ssh.userKeys;
    initialUsers.hermes = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILCUueCIRiGWWWsDrwi828G32afRHHpBOisbbYJzRFjn"
    ];
    initialUsers.claude = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIOLN3ec0oA0Md/9RZEpcoWv3hgWo1aRBco9PZSkWWQl"
    ];
    initialUsers.bevy_voxel = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMR32OsK8nVYi7GruL6J4JszDzb+nrBwEBYBhrRIdyx7"
    ];
    initialUsers.kiln = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFkc3tEl1gL/ie2aRlqHCahkdZaVw6JLJ8ooOSGio7sE"
    ];
    nginx.enable = true;
    # The kiln games, for everybody. Only kiln's deploy workflow on Gitea
    # holds the key of this user.
    publicSites."kiln.neet.dev" = {
      user = "kiln";
      project = "www";
      useACMEHost = "neet.dev";
    };
  };

  # Where two players of a kiln game meet: wss://kiln.neet.dev/ws/<game>/new.
  services.kiln-relay = {
    enable = true;
    host = "kiln.neet.dev";
    games = [ "kilnkeeper" ];
  };

  # push notifications
  services.ntfy-sh.enable = true;
  services.ntfy-sh.hostname = "ntfy.neet.dev";

  # uptime monitoring
  services.gatus.enable = true;
  services.gatus.hostname = "status.neet.dev";

  # fleet metrics
  services.victoriametrics.enable = true;
  services.victoriametrics.hostname = "metrics.kif.neet.dev";
  services.grafana.enable = true;
  services.grafana.hostname = "grafana.kif.neet.dev";
  services.grafana.diskAlerts.warningHosts = [ "kif" "s0" ];

  # fleet service inventory, generated from this flake
  services.service-inventory = {
    enable = true;
    hostname = "inventory.kif.neet.dev";
    useACMEHost = "kif.neet.dev";
  };

  # Keep public web listeners open overall, but pin selected vhosts to the
  # tailnet address.
  services.nginx.virtualHosts."runyan.org" = {
    tailscaleOnly = true;
    useACMEHost = "runyan.org";
  };
  services.nginx.virtualHosts."collabora.runyan.org" = {
    tailscaleOnly = true;
    useACMEHost = "runyan.org";
  };
  services.nginx.virtualHosts."whiteboard.runyan.org" = {
    tailscaleOnly = true;
    useACMEHost = "runyan.org";
  };
  services.nginx.virtualHosts."neet.space" = {
    tailscaleOnly = true;
    useACMEHost = "neet.space";
  };
  services.nginx.virtualHosts."chat.neet.space" = {
    tailscaleOnly = true;
    useACMEHost = "neet.space";
  };
  services.nginx.virtualHosts."turn.neet.space" = {
    tailscaleOnly = true;
    useACMEHost = "neet.space";
  };
  services.nginx.virtualHosts."git.neet.dev" = {
    tailscaleOnly = true;
    useACMEHost = "neet.dev";
    extraConfig = ''
      client_max_body_size 1g;
    '';
  };
  services.nginx.virtualHosts."irc.neet.dev" = {
    tailscaleOnly = true;
    useACMEHost = "neet.dev";
  };
  services.nginx.virtualHosts."status.neet.dev" = {
    tailscaleOnly = true;
    useACMEHost = "neet.dev";
  };
  services.nginx.virtualHosts."metrics.kif.neet.dev" = {
    tailscaleOnly = true;
    useACMEHost = "kif.neet.dev";
  };
  services.nginx.virtualHosts."grafana.kif.neet.dev" = {
    tailscaleOnly = true;
    useACMEHost = "kif.neet.dev";
  };
  services.nginx.virtualHosts."ntfy.neet.dev" = {
    useACMEHost = "neet.dev";
  };
  # Public upload-link host for thelounge; wildcard DNS-01 cert avoids the
  # http-01 chicken-and-egg while DNS still points at ponyo during cutover.
  services.nginx.virtualHosts."files.neet.cloud" = {
    useACMEHost = "neet.cloud";
  };
}
