{ config, lib, pkgs, ... }:

let
  cfg = config.services.kiln-relay;
  address = "127.0.0.1:${toString cfg.port}";
in
{
  options.services.kiln-relay = {
    enable = lib.mkEnableOption "the relay where two players of a kiln game meet, under /ws/ of a public site";

    package = lib.mkPackageOption pkgs "kiln-relay" { };

    host = lib.mkOption {
      type = lib.types.str;
      example = "kiln.example.com";
      description = ''
        The nginx virtual host, declared elsewhere, that gets the relay at
        /ws/. Only pages of this host may connect.
      '';
    };

    games = lib.mkOption {
      type = lib.types.nonEmptyListOf (lib.types.strMatching "[a-z0-9-]{1,24}");
      example = [ "kilnkeeper" ];
      description = "The games that have rooms: wss://<host>/ws/<game>/new.";
    };

    connections = lib.mkOption {
      type = lib.types.ints.between 2 900;
      default = 128;
      description = "Connections nginx lets through to the relay at once: two for a room in play.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 7878;
      description = "Port on localhost for the relay.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Whoever connects is a stranger, and the relay needs nothing of the
    # machine but its one socket.
    systemd.services.kiln-relay = {
      description = "Relay where two players of a kiln game meet";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      serviceConfig = {
        ExecStart = lib.escapeShellArgs ([ (lib.getExe cfg.package) "--public" ]
          ++ lib.concatMap (game: [ "--game" game ]) cfg.games
          ++ [ "--origin" "https://${cfg.host}" "--address-header" "X-Real-IP" address ]);
        Restart = "always";
        RestartSec = 2;

        DynamicUser = true;
        # More than the relay's 1024 connections: out of descriptors it
        # could not even refuse.
        LimitNOFILE = 4096;
        # A thread a connection.
        TasksMax = 1200;
        # The system's buffers for a connection count too: about 150 KiB
        # each when nobody reads, 1024 times.
        MemoryMax = "512M";
        MemorySwapMax = 0;
        CPUQuota = "100%";

        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
        CapabilityBoundingSet = "";
        AmbientCapabilities = "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        PrivateUsers = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        RemoveIPC = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" "~@privileged" "~@resources" ];
        UMask = "0077";
      };
    };

    services.nginx.appendHttpConfig = ''
      # A visitor is an IPv4 address, or the first three groups of an IPv6
      # address where they are written out: whoever holds a network that
      # size is not kept out by counting addresses anyway. The relay counts
      # more finely by itself.
      map $remote_addr $kiln_relay_visitor {
        "~^(?<network>[0-9a-f]+:[0-9a-f]+:[0-9a-f]+):" $network;
        default $remote_addr;
      }
      limit_conn_zone $kiln_relay_visitor zone=kiln_relay_visitor:1m;
      limit_conn_zone $server_name zone=kiln_relay_all:1m;
      limit_req_zone $kiln_relay_visitor zone=kiln_relay_arrivals:1m rate=1r/s;
    '';

    services.nginx.virtualHosts.${cfg.host}.locations."/ws/" = {
      # The trailing slash takes /ws off the path.
      proxyPass = "http://${address}/";
      proxyWebsockets = true;
      extraConfig = ''
        # The relay's own limit for one address, so that it is nginx that
        # refuses.
        limit_conn kiln_relay_visitor 8;
        # nginx's sockets are the system's to size: for a connection that
        # floods, or whose player does not read, some 6 MiB are held before
        # anything gives. This many connections bound that to under 1 GiB.
        limit_conn kiln_relay_all ${toString cfg.connections};
        limit_req zone=kiln_relay_arrivals burst=10 nodelay;
        limit_conn_status 429;
        limit_req_status 429;
        # The relay pings every 5 s; a connection silent for longer is dead.
        proxy_read_timeout 30s;
        proxy_send_timeout 30s;
      '';
    };
  };
}
