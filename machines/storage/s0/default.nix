{ config, pkgs, lib, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./frigate.nix
    ./home-automation.nix
    ./jellyfin-tvdb.nix
    ./media.nix
    ./ups.nix
  ];

  networking.hostName = "s0";

  ntfy-alerts.ignoredUnits = [ "logrotate" ];
  ntfy-alerts.ignoreTransientContainerUnitFailures = true;
  # FlareSolverr's Chromium startup self-test fails on boot and systemd
  # restarts it fine; only alert if it is still unhealthy after settling.
  ntfy-alerts.recoveryChecks.flaresolverr = {
    delaySec = 180;
    check = ''
      ${pkgs.curl}/bin/curl --silent --fail --max-time 10 \
        --output /dev/null http://127.0.0.1:48072/health
    '';
  };
  ntfy-alerts.recoveryChecks.transmission = {
    delaySec = 45;
    check = ''
      ${pkgs.curl}/bin/curl --silent --show-error --max-time 10 \
        --output /dev/null http://transmission.containers:8080/transmission/rpc
    '';
  };
  ntfy-alerts.dimmTempCheck.enable = true;
  ntfy-alerts.edacCheck.enable = true;

  # Super I/O (NCT6799) rail voltages and fan speeds for node_exporter;
  # the driver has no ACPI alias, so it is never autoloaded.
  boot.kernelModules = [ "nct6775" ];

  # system.autoUpgrade.enable = true;


  services.iperf3.enable = true;
  services.iperf3.openFirewall = true;

  # p2p mesh network
  services.tailscale.exitNode = true;

  # for education purposes only
  services.pykms.enable = true;
  services.pykms.openFirewallPort = true;

  # samba
  services.samba.enable = true;

  # VAAPI decode/encode comes from mesa's radeonsi driver (Ryzen 7900X iGPU),
  # which hardware.graphics.enable already provides
  hardware.graphics = {
    enable = true;
    extraPackages = with pkgs; [
      rocmPackages.clr.icd # OpenCL filter support (hardware tonemapping and subtitle burn-in)
    ];
  };

  # nginx
  services.nginx = {
    enable = true;
    openFirewall = false; # All nginx services are internal
    # Container names resolve through the static /etc/hosts entries of pia-vpn.
    checkConfig.skips = [ "stale_dns_cache" ];
    virtualHosts =
      let
        mkHost = external: locations:
          {
            ${external} = {
              useACMEHost = "s0.neet.dev"; # Use wildcard cert
              forceSSL = true;
              inherit locations;
            };
          };
        proxyLocation = internal: {
          proxyPass = internal;
          proxyWebsockets = true;
        };
        mkVirtualHost = external: internal:
          mkHost external { "/" = proxyLocation internal; };
        # A proxied app whose entry documents must never be served from the
        # client's cache. Apps served out of the Nix store (ASP.NET, Express)
        # derive their static-file ETag from the 1970 store mtime and the file
        # length, so a new release whose entry document keeps its length answers
        # 304 to the old ETag and leaves clients on a document whose bundle URLs
        # no longer exist. A service worker script is an entry document too: its
        # precache list holds fixed-length hashes, and a 304 means it never updates.
        mkFreshIndexHost = external: internal: indexPaths:
          mkFreshHost external internal (map (p: "= ${p}") indexPaths);
        # The same, for entry documents that only an nginx location match can
        # describe, such as a single-page app answering on every path beside its
        # assets.
        mkFreshHost = external: internal: matches:
          mkHost external ({ "/" = proxyLocation internal; } // lib.genAttrs
            matches
            (_: {
              proxyPass = internal;
              extraConfig = ''
                proxy_set_header If-None-Match "";
                proxy_set_header If-Modified-Since "";
                proxy_hide_header ETag;
                proxy_hide_header Last-Modified;
                proxy_hide_header Cache-Control;
                add_header Cache-Control "no-store";
              '';
            }));
        mkStaticHost = external: static:
          mkHost external {
            "/" = {
              root = static;
              tryFiles = "$uri /index.html ";
            };
          };
      in
      lib.mkMerge [
        (mkFreshIndexHost "bazarr.s0.neet.dev" "http://servarr.containers:6767" [ "/sw.js" ])
        (mkVirtualHost "radarr.s0.neet.dev" "http://servarr.containers:7878")
        (mkVirtualHost "lidarr.s0.neet.dev" "http://servarr.containers:8686")
        (mkVirtualHost "sonarr.s0.neet.dev" "http://servarr.containers:8989")
        (mkVirtualHost "prowlarr.s0.neet.dev" "http://servarr.containers:9696")
        (mkVirtualHost "transmission.s0.neet.dev" "http://transmission.containers:8080")
        (mkFreshHost "unifi.s0.neet.dev" "https://localhost:8443" [ "~ ^/manage/(?!angular/)" ])
        (mkFreshIndexHost "jellyfin.s0.neet.dev" "http://localhost:8096" [ "/web/" "/web/index.html" "/web/serviceworker.js" ])
        (mkStaticHost "s0.neet.dev" config.services.dashy.finalDrv)
        {
          # Landing page LAN redirect
          "s0" = {
            default = true;
            redirectCode = 302;
            globalRedirect = "s0.neet.dev";
          };
        }
        (mkFreshIndexHost "ha.s0.neet.dev" "http://localhost:${toString config.services.home-assistant.config.http.server_port}" [ "/service_worker.js" ])
        (mkVirtualHost "esphome.s0.neet.dev" "http://localhost:6052")
        (mkVirtualHost "zigbee.s0.neet.dev" "http://localhost:55834")
        {
          "frigate.s0.neet.dev" = {
            # Just configure SSL, frigate module configures the rest of nginx
            useACMEHost = "s0.neet.dev";
            forceSSL = true;
          };
        }
        (mkVirtualHost "vacuum.s0.neet.dev" "http://192.168.1.125") # valetudo
        (mkVirtualHost "sandman.s0.neet.dev" "http://192.168.0.109:3000") # es
        (mkVirtualHost "todo.s0.neet.dev" "http://localhost:${toString config.services.vikunja.port}")
        (mkFreshIndexHost "budget.s0.neet.dev" "http://localhost:${toString config.services.actual.settings.port}" [ "/" "/index.html" "/sw.js" ]) # actual budget
        (mkVirtualHost "linkwarden.s0.neet.dev" "http://localhost:${toString config.services.linkwarden.port}")
        (mkVirtualHost "memos.s0.neet.dev" "http://localhost:${toString config.services.memos.settings.MEMOS_PORT}")
        (mkVirtualHost "outline.s0.neet.dev" "http://localhost:${toString config.services.outline.port}")
      ];

    tailscaleAuth = {
      enable = false; # Disabled for now because it doesn't work with tailscale's ACL tagged groups
      virtualHosts = [
        "bazarr.s0.neet.dev"
        "radarr.s0.neet.dev"
        "lidarr.s0.neet.dev"
        "sonarr.s0.neet.dev"
        "prowlarr.s0.neet.dev"
        "transmission.s0.neet.dev"
        "unifi.s0.neet.dev"
        "jellyfin.s0.neet.dev"
        "s0.neet.dev"
        # "ha.s0.neet.dev" # messes up home assistant
        "esphome.s0.neet.dev"
        "zigbee.s0.neet.dev"
        "vacuum.s0.neet.dev"
        "todo.s0.neet.dev"
        "budget.s0.neet.dev"
        "linkwarden.s0.neet.dev"
        # "memos.s0.neet.dev" # messes up memos /auth route
        # "outline.s0.neet.dev" # messes up outline /auth route
      ];
      expectedTailnet = "koi-bebop.ts.net";
    };
  };

  virtualisation.oci-containers.backend = "podman";
  virtualisation.podman.dockerSocket.enable = true; # TODO needed?
  services.dashy = {
    enable = true;
    settings = import ./dashy.nix;
  };

  services.unifi = {
    enable = true;
    openMinimalFirewall = true;
  };

  services.vikunja = {
    enable = true;
    port = 61473;
    frontendScheme = "https";
    frontendHostname = "todo.s0.neet.dev";
    settings = {
      service.enableregistration = false;
    };
  };
  # DynamicUser: /var/lib/vikunja is a symlink, which restic stores as a
  # symlink. Back up the target.
  backup.group."vikunja" = {
    paths = [ "/var/lib/private/vikunja" ];
    sqlite = [ "/var/lib/private/vikunja/vikunja.db" ];
  };

  services.actual.enable = true;

  services.linkwarden = {
    enable = true;
    enableRegistration = true;
    port = 41709;
    environment.NEXTAUTH_URL = "https://linkwarden.s0.neet.dev/api/v1/auth";
    environmentFile = "/run/agenix/linkwarden-environment";
  };
  age.secrets.linkwarden-environment.file = "${config.inputs.secrets}/linkwarden-environment.age";
  # Linkwarden reads its environment file only at start.
  systemd.services.linkwarden.restartTriggers = [
    (builtins.hashFile "sha256" config.age.secrets.linkwarden-environment.file)
  ];
  backup.group."linkwarden".paths = [ "/var/lib/linkwarden" ];

  # Nightly logical dumps of every database (linkwarden, outline, atticd) so
  # restic captures a consistent copy; the live cluster directory is not
  # safe to copy while it runs.
  services.postgresqlBackup = {
    enable = true;
    backupAll = true;
  };
  backup.group."postgresql".paths = [ config.services.postgresqlBackup.location ];
  services.meilisearch = {
    enable = true;
    package = pkgs.meilisearch;
  };

  services.flaresolverr = {
    enable = true;
    port = 48072;
  };

  services.memos = {
    enable = true;
    settings = {
      MEMOS_MODE = "prod";
      MEMOS_ADDR = "127.0.0.1";
      MEMOS_PORT = "57643";
      MEMOS_DATA = config.services.memos.dataDir;
      MEMOS_DRIVER = "sqlite";
      MEMOS_INSTANCE_URL = "https://memos.s0.neet.dev";
    };
  };
  # ReadWritePaths doesn't work with ProtectSystem=strict on ZFS submounts (/var/lib is a separate dataset)
  systemd.services.memos.serviceConfig.ProtectSystem = lib.mkForce "full";
  backup.group."memos" = {
    paths = [ config.services.memos.dataDir ];
    exclude = [ ".thumbnail_cache" ];
    sqlite = [ "${config.services.memos.dataDir}/memos_prod.db" ];
  };

  services.outline = {
    enable = true;
    forceHttps = false; # https through nginx
    port = 43933;
    publicUrl = "https://outline.s0.neet.dev";
    storage.storageType = "local";
    smtp = {
      secure = true;
      fromEmail = "robot@runyan.org";
      username = "robot@runyan.org";
      replyEmail = "robot@runyan.org";
      host = "mail.neet.dev";
      port = 465;
      passwordFile = "/run/agenix/robots-email-pw";
    };
  };
  age.secrets.robots-email-pw = {
    file = "${config.inputs.secrets}/robots-email-pw.age";
    owner = config.services.outline.user;
  };
  systemd.services.outline.restartTriggers = [
    (builtins.hashFile "sha256" config.age.secrets.robots-email-pw.file)
  ];

  boot.binfmt.emulatedSystems = [ "aarch64-linux" "armv7l-linux" ];
}
