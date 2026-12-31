{
  appConfig = {
    theme = "vaporware";
    customColors = {
      "material-dark-original" = {
        primary = "#f36558";
        background = "#39434C";
        "background-darker" = "#eb615c";
        "material-light" = "#f36558";
        "item-text-color" = "#ff948a";
        "curve-factor" = "5px";
      };
    };
    enableErrorReporting = false;
    layout = "auto";
    iconSize = "large";
    language = "en";
    startingView = "default";
    defaultOpeningMethod = "sametab";
    statusCheck = true;
    statusCheckInterval = 20;
    faviconApi = "faviconkit";
    routingMode = "history";
    enableMultiTasking = false;
    webSearch = {
      disableWebSearch = false;
      searchEngine = "duckduckgo";
      openingMethod = "sametab";
      searchBangs = { };
    };
    enableFontAwesome = true;
    cssThemes = [ ];
    externalStyleSheet = [ ];
    hideComponents = {
      hideHeading = false;
      hideNav = false;
      hideSearch = false;
      hideSettings = false;
      hideFooter = false;
      hideSplashScreen = false;
    };
    auth = {
      enableGuestAccess = false;
      users = [ ];
      enableKeycloak = false;
      keycloak = { };
    };
    allowConfigEdit = true;
    enableServiceWorker = false;
    disableContextMenu = false;
    disableUpdateChecks = false;
    disableSmartSort = false;
  };

  pageInfo = {
    title = "s0";
    description = "s0";
  };

  sections = [
    (
      let
        # Define the media section items once.
        mediaItems = {
          jellyfin = {
            title = "Jellyfin";
            icon = "hl-jellyfin";
            url = "https://jellyfin.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "0_1956_jellyfin";
          };
          sonarr = {
            title = "Sonarr";
            description = "Manage TV";
            icon = "hl-sonarr";
            url = "https://sonarr.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "1_1956_sonarr";
          };
          radarr = {
            title = "Radarr";
            description = "Manage Movies";
            icon = "hl-radarr";
            url = "https://radarr.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "2_1956_radarr";
          };
          lidarr = {
            title = "Lidarr";
            description = "Manage Music";
            icon = "hl-lidarr";
            url = "https://lidarr.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "3_1956_lidarr";
          };
          prowlarr = {
            title = "Prowlarr";
            description = "Indexers";
            icon = "hl-prowlarr";
            url = "https://prowlarr.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "4_1956_prowlarr";
          };
          bazarr = {
            title = "Bazarr";
            description = "Subtitles";
            icon = "hl-bazarr";
            url = "https://bazarr.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "5_1956_bazarr";
          };
          transmission = {
            title = "Transmission";
            description = "Torrenting";
            icon = "hl-transmission";
            url = "https://transmission.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "7_1956_transmission";
          };
        };
        # Build the list once.
        mediaList = [
          mediaItems.jellyfin
          mediaItems.sonarr
          mediaItems.radarr
          mediaItems.lidarr
          mediaItems.prowlarr
          mediaItems.bazarr
          mediaItems.transmission
        ];
      in
      {
        name = "Media & Entertainment";
        icon = "fas fa-photo-video";
        displayData = {
          sortBy = "most-used";
          cols = 1;
          rows = 1;
          collapsed = false;
          hideForGuests = false;
        };
        items = mediaList;
        filteredItems = mediaList;
      }
    )
    (
      let
        networkItems = {
          gateway = {
            title = "Gateway";
            description = "leela: DHCP leases and DNS stats";
            icon = "hl-grafana";
            url = "https://grafana.kif.neet.dev/d/dhcp-leases";
            target = "sametab";
            statusCheck = false;
            id = "0_746_gateway";
          };
          wireless = {
            title = "Wireless";
            description = "openwrt (ish)";
            icon = "hl-openwrt";
            url = "http://PacketProvocateur.lan";
            target = "sametab";
            statusCheck = true;
            id = "1_746_wireless";
          };
          unifi = {
            title = "Unifi";
            description = "unifi.s0.neet.dev";
            icon = "hl-unifi";
            url = "https://unifi.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "2_746_unifi";
          };
        };
        networkList = [
          networkItems.gateway
          networkItems.wireless
          networkItems.unifi
        ];
      in
      {
        name = "Network";
        icon = "fas fa-network-wired";
        items = networkList;
        filteredItems = networkList;
        displayData = {
          sortBy = "default";
          rows = 1;
          cols = 1;
          collapsed = false;
          hideForGuests = false;
        };
      }
    )

    (
      let
        servicesItems = {
          ntfy = {
            title = "ntfy";
            description = "ntfy.neet.dev";
            icon = "hl-ntfy";
            url = "https://ntfy.neet.dev";
            target = "sametab";
            statusCheck = true;
            id = "7_836_ntfy";
          };
          hermes-memories = {
            title = "Hermes Memories";
            description = "Hindsight memory control plane";
            icon = "fas fa-brain";
            url = "https://hermes-memories.fry.neet.dev";
            target = "sametab";
            statusCheck = true;
            id = "8_836_hermes_memories";
          };
          kiln-duel = {
            title = "Kiln Duel Relay";
            description = "Kilnkeeper two-player WebSocket relay";
            icon = "fas fa-fire";
            url = "https://kiln-duel.fry.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "19_836_kiln_duel";
          };
          hermes = {
            title = "Hermes";
            description = "Hermes Agent dashboard";
            icon = "fas fa-robot";
            url = "https://hermes.fry.neet.dev";
            target = "sametab";
            statusCheck = true;
            id = "9_836_hermes";
          };
          llm = {
            title = "llama.cpp";
            description = "Mistral 5 Nano on fry";
            icon = "fas fa-microchip";
            url = "https://llm.fry.neet.dev";
            target = "sametab";
            statusCheck = true;
            id = "20_836_llm";
          };
          gitea = {
            title = "Gitea";
            description = "git.neet.dev";
            icon = "hl-gitea";
            url = "https://git.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "10_836_gitea";
          };
          element = {
            title = "Element";
            description = "chat.neet.space";
            icon = "hl-element";
            url = "https://chat.neet.space";
            target = "sametab";
            statusCheck = false;
            id = "11_836_element";
          };
          nextcloud = {
            title = "Nextcloud";
            description = "runyan.org";
            icon = "hl-nextcloud";
            url = "https://runyan.org";
            target = "sametab";
            statusCheck = false;
            id = "12_836_nextcloud";
          };
          roundcube = {
            title = "Roundcube";
            description = "webmail.kif.neet.dev";
            icon = "hl-roundcube";
            url = "https://webmail.kif.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "13_836_roundcube";
          };
          thelounge = {
            title = "TheLounge";
            description = "irc.neet.dev";
            icon = "hl-thelounge";
            url = "https://irc.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "14_836_thelounge";
          };
          pgs = {
            title = "pgs";
            description = "sites.neet.dev";
            icon = "fas fa-globe";
            url = "https://sites.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "15_836_pgs";
          };
          kiln = {
            title = "kiln";
            description = "The kiln games, public";
            icon = "fas fa-gamepad";
            url = "https://kiln.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "21_836_kiln";
          };
          status = {
            title = "Status";
            description = "status.neet.dev";
            icon = "hl-gatus";
            url = "https://status.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "16_836_status";
          };
          grafana = {
            title = "Grafana";
            description = "grafana.kif.neet.dev";
            icon = "hl-grafana";
            url = "https://grafana.kif.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "17_836_grafana";
          };
          metrics = {
            title = "VictoriaMetrics";
            description = "metrics.kif.neet.dev";
            icon = "hl-victoriametrics";
            url = "https://metrics.kif.neet.dev/vmui";
            target = "sametab";
            statusCheck = false;
            id = "18_836_metrics";
          };
          inventory = {
            title = "Service inventory";
            description = "inventory.kif.neet.dev";
            icon = "fas fa-sitemap";
            url = "https://inventory.kif.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "19_836_inventory";
          };
        };
        servicesList = [
          servicesItems.ntfy
          servicesItems.hermes-memories
          servicesItems.hermes
          servicesItems.kiln-duel
          servicesItems.gitea
          servicesItems.element
          servicesItems.nextcloud
          servicesItems.roundcube
          servicesItems.thelounge
          servicesItems.pgs
          servicesItems.kiln
          servicesItems.status
          servicesItems.grafana
          servicesItems.metrics
          servicesItems.inventory
          servicesItems.llm
        ];
      in
      {
        name = "Services";
        icon = "fas fa-monitor-heart-rate";
        items = servicesList;
        filteredItems = servicesList;
        displayData = {
          sortBy = "default";
          rows = 1;
          cols = 1;
          collapsed = false;
          hideForGuests = false;
        };
      }
    )

    (
      let
        haItems = {
          home-assistant = {
            title = "Home Assistant";
            description = "ha.s0.neet.dev";
            icon = "hl-home-assistant";
            url = "https://ha.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "0_4201_home-assistant";
          };
          esphome = {
            title = "ESPHome";
            description = "esphome.s0.neet.dev";
            icon = "hl-esphome";
            url = "https://esphome.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "1_4201_esphome";
          };
          zigbee2mqtt = {
            title = "Zigbee2MQTT";
            description = "zigbee.s0.neet.dev";
            icon = "hl-zigbee2mqtt";
            url = "https://zigbee.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "2_4201_zigbee2mqtt";
          };
          frigate = {
            title = "Frigate";
            description = "frigate.s0.neet.dev";
            icon = "hl-frigate";
            url = "https://frigate.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "3_4201_frigate";
          };
          valetudo = {
            title = "Valetudo";
            description = "vacuum.s0.neet.dev";
            icon = "hl-valetudo";
            url = "https://vacuum.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "4_4201_valetudo";
          };
          sandman = {
            title = "Sandman";
            description = "sandman.s0.neet.dev";
            icon = "fas fa-bed";
            url = "https://sandman.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "5_4201_sandman";
          };
          music-assistant = {
            title = "Music Assistant";
            description = "s0:8095";
            icon = "hl-music-assistant";
            url = "http://s0.koi-bebop.ts.net:8095";
            target = "sametab";
            statusCheck = false;
            id = "6_4201_music-assistant";
          };
        };
        haList = [
          haItems.home-assistant
          haItems.esphome
          haItems.zigbee2mqtt
          haItems.frigate
          haItems.valetudo
          haItems.sandman
          haItems.music-assistant
        ];
      in
      {
        name = "Home Automation";
        icon = "fas fa-home";
        items = haList;
        filteredItems = haList;
        displayData = {
          sortBy = "default";
          rows = 1;
          cols = 1;
          collapsed = false;
          hideForGuests = false;
        };
      }
    )

    (
      let
        prodItems = {
          vikunja = {
            title = "Vikunja";
            description = "todo.s0.neet.dev";
            icon = "hl-vikunja";
            url = "https://todo.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "0_5301_vikunja";
          };
          actual = {
            title = "Actual Budget";
            description = "budget.s0.neet.dev";
            icon = "hl-actual-budget";
            url = "https://budget.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "1_5301_actual";
          };
          linkwarden = {
            title = "Linkwarden";
            description = "linkwarden.s0.neet.dev";
            icon = "hl-linkwarden";
            url = "https://linkwarden.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "2_5301_linkwarden";
          };
          memos = {
            title = "Memos";
            description = "memos.s0.neet.dev";
            icon = "hl-memos";
            url = "https://memos.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "3_5301_memos";
          };
          outline = {
            title = "Outline";
            description = "outline.s0.neet.dev";
            icon = "hl-outline";
            url = "https://outline.s0.neet.dev";
            target = "sametab";
            statusCheck = false;
            id = "4_5301_outline";
          };
        };
        prodList = [
          prodItems.vikunja
          prodItems.actual
          prodItems.linkwarden
          prodItems.memos
          prodItems.outline
        ];
      in
      {
        name = "Productivity";
        icon = "fas fa-tasks";
        items = prodList;
        filteredItems = prodList;
        displayData = {
          sortBy = "default";
          rows = 1;
          cols = 1;
          collapsed = false;
          hideForGuests = false;
        };
      }
    )
  ];
}
