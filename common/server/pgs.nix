{ config, lib, pkgs, ... }:

let
  cfg = config.services.pgs;
  env = {
    DATABASE_URL = "${cfg.dataDir}/pgs.sqlite3";
    FS_STORAGE_DIR = "${cfg.dataDir}/storage";
    PGS_CACHE_TTL = cfg.cacheTtl;
    PGS_DOMAIN = cfg.domain;
    PGS_HOST = cfg.sshHost;
    PGS_MAX_ASSET_SIZE = toString cfg.maxAssetSize;
    PGS_MAX_SIZE = toString cfg.maxSize;
    PGS_PROTOCOL = "https";
    PGS_PROM_PORT = toString cfg.prometheusPort;
    PGS_SSH_HOST = cfg.sshHost;
    PGS_SSH_PORT = toString cfg.sshPort;
    PGS_WEB_PORT = toString cfg.webPort;
    STORAGE_ADAPTER = "fs";
    USE_IMGPROXY = "0";
  };

  initialUserArgs = lib.concatMapStringsSep " "
    (user: lib.concatMapStringsSep " "
      (key: "${lib.escapeShellArg user} ${lib.escapeShellArg key}")
      cfg.initialUsers.${user})
    (lib.attrNames cfg.initialUsers);
  sqlString = s: "'${lib.replaceStrings [ "'" ] [ "''" ] s}'";

  # pgs only takes uploads from a user that holds the "pgs" (or "plus")
  # feature, and `pgs init` gives its features to user 1, whoever it was asked
  # to make.
  grantUploads = pkgs.writeText "pgs-grant-uploads.sql" ''
    .timeout 10000
    INSERT INTO feature_flags (user_id, name, expires_at)
    SELECT id, 'pgs', '2100-01-01' FROM app_users
    WHERE name IN (${lib.concatMapStringsSep ", " sqlString (lib.attrNames cfg.initialUsers)})
      AND id NOT IN (SELECT user_id FROM feature_flags WHERE name = 'pgs');
  '';
  wildcardHosts = [ "" "0.0.0.0" "::" "[::]" ];
  initUserUnit = lib.optional (cfg.initialUsers != { }) "pgs-init-users.service";

  # The path to a file on a static site is made of unreserved URL characters
  # and slashes, and never climbs out with "..". Anything else — any "%", so
  # every percent-encoded byte, a backslash, a control character, a space — is
  # not a path to a file here, and nginx answers it before pgs can decode it
  # and act on what it decodes. Both lines are needed: the first passes "/../"
  # (its characters are all allowed), the second stops it. The query is left
  # alone, since pgs does not route on it (USE_IMGPROXY is off) and a link may
  # carry an encoded URL there.
  confinePath = ''
    if ($request_uri !~ "^/[A-Za-z0-9/._~-]*(\?|\z)") {
      return 404;
    }
    if ($request_uri ~ "^[^?]*/\.\.(/|\?|\z)") {
      return 404;
    }
  '';

  # One project, served to the internet under a name of its own. The Host that
  # reaches pgs is fixed here, so no request chooses which site answers, and
  # only reading is let through.
  mkPublicSite = host: site: {
    useACMEHost = site.useACMEHost;
    enableACME = lib.mkDefault (site.useACMEHost == null);
    forceSSL = true;
    extraConfig = confinePath;
    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString cfg.webPort}";
      # They would pass the Host the visitor sent.
      recommendedProxySettings = false;
      extraConfig = ''
        limit_except GET {
          deny all;
        }
        proxy_http_version 1.1;
        proxy_set_header Host ${site.user}-${site.project}.${cfg.domain};
        proxy_set_header Connection "";
        proxy_set_header Upgrade "";
        proxy_set_header Forwarded "";
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host "";
        proxy_set_header X-Forwarded-Server "";
        proxy_set_header X-Host "";
        proxy_set_header X-Original-Host "";
        proxy_set_header X-HTTP-Host-Override "";
        proxy_set_header X-Original-URL "";
        proxy_set_header X-Rewrite-URL "";
      '';
    };
  };
in
{
  options.services.pgs = {
    enable = lib.mkEnableOption "pgs static site hosting";

    package = lib.mkPackageOption pkgs "pgs" { };

    domain = lib.mkOption {
      type = lib.types.str;
      example = "sites.example.com";
      description = "Base pgs domain. Projects are served as subdomains of this domain.";
    };

    dataDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/pgs";
      description = "Directory for the pgs SQLite database, uploaded site storage, and SSH host key.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = "pgs";
      description = "Dedicated Unix user that runs pgs.";
    };

    group = lib.mkOption {
      type = lib.types.str;
      default = "pgs";
      description = "Dedicated Unix group that runs pgs.";
    };

    webPort = lib.mkOption {
      type = lib.types.port;
      default = 3005;
      description = "Local HTTP port for the pgs web service.";
    };

    sshHost = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address for the pgs SSH server to bind.";
    };

    sshPort = lib.mkOption {
      type = lib.types.port;
      default = 2222;
      description = "Port for the pgs SSH upload service.";
    };

    prometheusPort = lib.mkOption {
      type = lib.types.port;
      default = 9225;
      description = "Prometheus metrics port for the pgs SSH server.";
    };

    cacheTtl = lib.mkOption {
      type = lib.types.str;
      default = "600s";
      description = "pgs HTTP cache TTL, parsed by Go time.ParseDuration.";
    };

    maxSize = lib.mkOption {
      type = lib.types.ints.positive;
      default = 25 * 1024 * 1024;
      description = "Maximum total storage quota per pgs user, in bytes.";
    };

    maxAssetSize = lib.mkOption {
      type = lib.types.ints.positive;
      default = 10 * 1024 * 1024;
      description = "Maximum size for an individual pgs uploaded asset, in bytes.";
    };

    initialUsers = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
      example = lib.literalExpression ''{ jeremy = [ "ssh-ed25519 AAAA..." ]; }'';
      description = "Initial pgs users and public keys to register on service start. They may upload. Existing keys are ignored.";
    };

    publicSites = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          user = lib.mkOption {
            type = lib.types.str;
            description = "The pgs user the project belongs to.";
          };
          project = lib.mkOption {
            type = lib.types.str;
            description = "The project to serve.";
          };
          useACMEHost = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Wildcard ACME certificate to reuse; a certificate of the site's own when null.";
          };
        };
      });
      default = { };
      example = lib.literalExpression ''{ "www.example.com" = { user = "jeremy"; project = "www"; }; }'';
      description = ''
        Projects served to the internet, each under the host name it is listed
        by. Everything else on this pgs stays where services.pgs.nginx puts it:
        a public site's virtual host reaches the one project and no other.
      '';
    };

    nginx = {
      enable = lib.mkEnableOption "nginx reverse proxy for pgs";

      tailscaleOnly = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Bind pgs nginx virtual hosts only to services.nginx.tailscaleListenAddress.";
      };

      useACMEHost = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = cfg.domain;
        defaultText = lib.literalExpression "config.services.pgs.domain";
        description = "Wildcard ACME certificate name to reuse for pgs nginx virtual hosts.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # backups
    backup.group."pgs".paths = [ cfg.dataDir ];

    users.groups.${cfg.group} = { };
    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
      home = cfg.dataDir;
      createHome = true;
      shell = "${pkgs.shadow}/bin/nologin";
    };

    systemd.tmpfiles.rules = [
      "d ${cfg.dataDir} 0750 ${cfg.user} ${cfg.group} - -"
      "d ${cfg.dataDir}/storage 0750 ${cfg.user} ${cfg.group} - -"
    ];

    systemd.services.pgs = {
      description = "pgs static site hosting";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ] ++ initUserUnit;
      wants = [ "network-online.target" ] ++ initUserUnit;
      environment = env;
      path = [ cfg.package ];
      preStart = ''
        set -euo pipefail
        mkdir -p ${cfg.dataDir}/ssh_data ${cfg.dataDir}/storage ${cfg.dataDir}/pkg/apps
        ln -sfn ${cfg.package}/share/pgs/pkg/apps/pgs ${cfg.dataDir}/pkg/apps/pgs
        chown -R ${cfg.user}:${cfg.group} ${cfg.dataDir}
      '' + lib.optionalString (!lib.elem cfg.sshHost wildcardHosts) ''
        # sshHost may be an address that appears after network-online.target,
        # such as the Tailscale one, and pgs exits when it cannot bind it.
        # A failed start alerts even when systemd restarts the unit, so wait
        # here; TimeoutStartSec bounds the wait.
        until [ -n "$(${lib.getExe' pkgs.iproute2 "ip"} -o addr show to ${lib.escapeShellArg cfg.sshHost})" ]; do
          sleep 0.2
        done
      '';
      serviceConfig = {
        ExecStart = "${lib.getExe cfg.package}";
        Restart = "on-failure";
        User = cfg.user;
        Group = cfg.group;
        WorkingDirectory = cfg.dataDir;
      };
    };

    systemd.services.pgs-init-users = lib.mkIf (cfg.initialUsers != { }) {
      description = "Initialize pgs users";
      before = [ "pgs.service" ];
      environment = env;
      path = [ cfg.package ];
      script = ''
        set -euo pipefail
        mkdir -p ${cfg.dataDir}/ssh_data ${cfg.dataDir}/storage
        chown -R ${cfg.user}:${cfg.group} ${cfg.dataDir}
        set -- '' + initialUserArgs + ''

        while [ "$#" -gt 0 ]; do
          user="$1"
          key="$2"
          shift 2
          ${lib.getExe cfg.package} init "$user" "$key" || true
        done
        ${lib.getExe pkgs.sqlite} -bail ${cfg.dataDir}/pgs.sqlite3 < ${grantUploads}
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = cfg.user;
        Group = cfg.group;
        WorkingDirectory = cfg.dataDir;
      };
    };

    services.nginx = lib.mkMerge [
      (lib.mkIf cfg.nginx.enable {
        enable = true;
        virtualHosts = {
          ${cfg.domain} = {
            tailscaleOnly = cfg.nginx.tailscaleOnly;
            useACMEHost = cfg.nginx.useACMEHost;
            forceSSL = true;
            locations."/".proxyPass = "http://127.0.0.1:${toString cfg.webPort}";
          };
          "*.${cfg.domain}" = {
            tailscaleOnly = cfg.nginx.tailscaleOnly;
            useACMEHost = cfg.nginx.useACMEHost;
            forceSSL = true;
            locations."/".proxyPass = "http://127.0.0.1:${toString cfg.webPort}";
          };
        };
      })
      (lib.mkIf (cfg.publicSites != { }) {
        enable = true;
        virtualHosts = lib.mapAttrs mkPublicSite cfg.publicSites;
      })
    ];
  };
}
