{ config, pkgs, lib, ... }:


let
  cfg = config.services.nextcloud;

  nextcloudHostname = "runyan.org";
  collaboraOnlineHostname = "collabora.runyan.org";
  whiteboardHostname = "whiteboard.runyan.org";
  whiteboardPort = 3002; # Seems impossible to change

  # Collabora needs the machine's public IP in the WOPI allowlist
  public_ip_address = config.thisMachine.config.publicIP;

in
{
  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = public_ip_address != null;
      message = ''
        services.nextcloud requires publicIP to be set in this machine's properties.nix
        (used for the Collabora WOPI allowlist).
      '';
    }];

    services.nextcloud = {
      https = true;
      package = pkgs.nextcloud35;
      hostName = nextcloudHostname;
      config.dbtype = "sqlite";

      # Apps
      extraAppsEnable = true;
      extraApps = with config.services.nextcloud.package.packages.apps; {
        # Want
        inherit end_to_end_encryption mail spreed;

        # For file and document editing (collabora online and excalidraw)
        inherit richdocuments whiteboard;

        # Might use
        inherit calendar qownnotesapi;

        # Try out
        # inherit bookmarks cookbook deck memories maps music news notes phonetrack polls forms;
      };

    };
    age.secrets.nextcloud-pw = {
      file = "${config.inputs.secrets}/nextcloud-pw.age";
      owner = "nextcloud";
    };

    # backups
    backup.group."nextcloud".paths = [
      config.services.nextcloud.home
    ];

    # The module's `return` directives, which nginx runs before allow/deny and
    # auth_request, are fixed redirects that disclose nothing. The skip covers
    # the whole machine: do not serve content with `return` from a protected
    # virtual host.
    services.nginx.checkConfig.skips = [ "return_bypasses_allow_deny" ];

    services.nginx.virtualHosts.${config.services.nextcloud.hostName} = {
      enableACME = lib.mkDefault true;
      forceSSL = true;
    };

    # collabora-online
    # https://diogotc.com/blog/collabora-nextcloud-nixos/
    services.collabora-online = {
      enable = true;
      port = 15972;
      settings = {
        # Rely on reverse proxy for SSL
        ssl = {
          enable = false;
          termination = true;
        };

        # Listen on loopback interface only
        net = {
          listen = "loopback";
          post_allow.host = [ "localhost" ];
        };

        # Restrict loading documents from WOPI Host
        storage.wopi = {
          "@allow" = true;
          host = [ config.services.nextcloud.hostName ];
        };

        server_name = collaboraOnlineHostname;
      };
    };
    services.nginx.virtualHosts.${config.services.collabora-online.settings.server_name} = {
      enableACME = lib.mkDefault true;
      forceSSL = true;
      locations."/" = {
        proxyPass = "http://localhost:${toString config.services.collabora-online.port}";
        proxyWebsockets = true;
      };
    };
    systemd.services.nextcloud-config-collabora =
      let
        wopi_url = "http://localhost:${toString config.services.collabora-online.port}";
        public_wopi_url = "https://${collaboraOnlineHostname}";
        wopi_allowlist = lib.concatStringsSep "," [
          "127.0.0.1"
          "::1"
          public_ip_address
        ];
      in
      {
        wantedBy = [ "multi-user.target" ];
        after = [ "nextcloud-setup.service" "coolwsd.service" ];
        requires = [ "coolwsd.service" ];
        path = [
          config.services.nextcloud.occ
        ];
        script = ''
          nextcloud-occ config:app:set richdocuments wopi_url --value ${lib.escapeShellArg wopi_url}
          nextcloud-occ config:app:set richdocuments public_wopi_url --value ${lib.escapeShellArg public_wopi_url}
          nextcloud-occ config:app:set richdocuments wopi_allowlist --value ${lib.escapeShellArg wopi_allowlist}
          nextcloud-occ richdocuments:setup
        '';
        serviceConfig = {
          Type = "oneshot";
        };
      };

    # Whiteboard
    services.nextcloud-whiteboard-server = {
      enable = true;
      settings.NEXTCLOUD_URL = "https://${nextcloudHostname}";
      secrets = [ "/run/agenix/whiteboard-server-jwt-secret" ];
    };
    systemd.services.nextcloud-whiteboard-server.restartTriggers = [
      (builtins.hashFile "sha256" "${config.inputs.secrets}/whiteboard-server-jwt-secret.age")
    ];
    systemd.services.nextcloud-config-whiteboard = {
      # Pushes the secret into the app config, so it reruns when it changes.
      restartTriggers = [
        (builtins.hashFile "sha256" "${config.inputs.secrets}/whiteboard-server-jwt-secret.age")
      ];
      wantedBy = [ "multi-user.target" ];
      after = [ "nextcloud-setup.service" ];
      requires = [ "nextcloud-setup.service" ];
      path = [
        config.services.nextcloud.occ
      ];
      script = ''
        nextcloud-occ config:app:set whiteboard collabBackendUrl --value="https://${whiteboardHostname}"
        # occ asks for confirmation before writing this key and takes a missing
        # terminal as a refusal while still exiting 0, so answer it and read the
        # value back.
        echo yes | nextcloud-occ config:app:set whiteboard jwt_secret_key --type=string --lazy --sensitive --value="$JWT_SECRET_KEY"
        [ "$(nextcloud-occ config:app:get whiteboard jwt_secret_key)" = "$JWT_SECRET_KEY" ]
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        EnvironmentFile = [ "/run/agenix/whiteboard-server-jwt-secret" ];
      };
    };
    age.secrets.whiteboard-server-jwt-secret.file = "${config.inputs.secrets}/whiteboard-server-jwt-secret.age";
    services.nginx.virtualHosts.${whiteboardHostname} = {
      enableACME = lib.mkDefault true;
      forceSSL = true;
      locations."/" = {
        proxyPass = "http://localhost:${toString whiteboardPort}";
        proxyWebsockets = true;
      };
    };
  };
}
