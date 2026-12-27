{ config, pkgs, lib, ... }:

let
  hermesWorkspaceIp = config.sandboxed-workspace.workspaces.hermes.ip;
  testIncusWorkspaceIp = config.sandboxed-workspace.workspaces.test-incus.ip;
  kilnDuelRelayPort = 7878;
in
{
  imports = [
    ./hardware-configuration.nix
    ./llama-server.nix
  ];

  steamvr.amdgpuHighPriority = true;

  # don't use remote builders
  nix.distributedBuilds = lib.mkForce false;

  ntfy-alerts.ignoredUnitPatterns = [ "drkonqi-coredump-processor@*" ];

  # Upstream interface for sandbox networking (NAT)
  networking.sandbox.upstreamInterface = lib.mkDefault "enp191s0";

  # The Kilnkeeper duel relay runs in the test-incus workspace. A VR headset on
  # the LAN speaks plain ws:// to it; browsers on Tailscale go through nginx.
  # The forward applies only to traffic arriving on the upstream interface.
  networking.nat.forwardPorts = [{
    proto = "tcp";
    sourcePort = kilnDuelRelayPort;
    destination = "${testIncusWorkspaceIp}:${toString kilnDuelRelayPort}";
  }];

  # Enable sandboxed workspace
  sandboxed-workspace = {
    enable = true;
    workspaces.test-incus = {
      type = "incus";
      autoStart = true;
      passHostGpu = true;
      # The kiln lab phone (Samsung Galaxy S20+), for the nightly benchmark's
      # phone lanes and the agents' adb. By vendor only: the product id
      # changes with the phone's USB mode.
      usbDevices.lab-phone.vendorId = "04e8";
      config = ./workspaces/test-container.nix;
      ip = "192.168.83.90";
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL0SNSy/MdW38NqKzLr1SG8WKrs8XkrqibacaJtJPzgW";
    };
    workspaces.hermes = {
      type = "incus";
      autoStart = true;
      passHostGpu = true;
      # Hermes verifies fixes by building them; without the nix sandbox a build
      # can pass there and still fail on every other builder.
      nesting = true;
      config = ./workspaces/hermes;
      ip = "192.168.83.91";
      extraMounts = {
        hermes-state = {
          hostPath = "/home/googlebot/sandboxed/hermes/hermes-state";
          containerPath = "/var/lib/hermes";
        };
        hermes-env = {
          hostPath = "/run/agenix/hermes-env";
          containerPath = "/etc/hermes-env";
          createHostPath = false; # managed by agenix
          shift = false; # /run is tmpfs; idmapping not supported
        };
        hermes-dashboard-env = {
          hostPath = "/run/agenix/hermes-dashboard-env";
          containerPath = "/etc/hermes-dashboard-env";
          createHostPath = false; # managed by agenix
          shift = false; # /run is tmpfs; idmapping not supported
        };
        hindsight-control-plane-access-key = {
          hostPath = "/run/agenix/hindsight-control-plane-access-key";
          containerPath = "/etc/hindsight-control-plane-access-key";
          createHostPath = false; # managed by agenix
          shift = false; # /run is tmpfs; idmapping not supported
        };
        ntfy-token = {
          hostPath = "/run/agenix/ntfy-token";
          containerPath = "/etc/ntfy-token";
          createHostPath = false; # managed by agenix
          shift = false; # /run is tmpfs; idmapping not supported
        };
        agent-email-pw = {
          hostPath = "/run/agenix/agent-email-pw";
          containerPath = "/etc/agent-email-pw";
          createHostPath = false; # managed by agenix
          shift = false; # /run is tmpfs; idmapping not supported
        };
      };
    };
  };
  # Bind-mounted into the hermes workspace with shift=false (tmpfs can't be
  # idmapped). Mode 0444 lets systemd inside the container read it via the
  # "other" bits — the file shows up as nobody:nogroup over an un-shifted mount.
  age.secrets.hermes-env = {
    file = "${config.inputs.secrets}/hermes-env.age";
    mode = "0444";
  };
  age.secrets.hermes-dashboard-env = {
    file = "${config.inputs.secrets}/hermes-dashboard-env.age";
    mode = "0444";
  };
  age.secrets.hindsight-control-plane-access-key = {
    file = "${config.inputs.secrets}/hindsight-control-plane-access-key.age";
    mode = "0444";
  };
  age.secrets.ntfy-token = {
    file = "${config.inputs.secrets}/ntfy-token.age";
    mode = "0444";
  };
  age.secrets.agent-email-pw = {
    file = "${config.inputs.secrets}/agent-email-pw.age";
    mode = "0444";
  };
  age.secrets.attic-netrc.mode = "0444";

  environment.systemPackages = with pkgs; [
    prismlauncher
    system76-keyboard-configurator
  ];

  # Open WebUI reads the key it sends to Hermes from its environment at start.
  systemd.services.open-webui.restartTriggers = [
    (builtins.hashFile "sha256" config.age.secrets.hermes-env.file)
  ];
  services.open-webui = {
    enable = true;
    host = "127.0.0.1"; # nginx proxy
    port = 12831;
    environmentFile = "/run/agenix/hermes-env";
    environment = {
      ANONYMIZED_TELEMETRY = "False";
      DO_NOT_TRACK = "True";
      SCARF_NO_ANALYTICS = "True";
      ENABLE_FORWARD_USER_INFO_HEADERS = "True";
      ENABLE_OLLAMA_API = "False";
      OPENAI_API_BASE_URL = "http://${hermesWorkspaceIp}:8642/v1";
    };
  };

  # nginx
  services.nginx = {
    enable = true;
    openFirewall = false; # All nginx services are internal
    tailscaleListenAddress = "100.117.73.96";
    virtualHosts =
      let
        mkHost = external: config:
          {
            ${external} = {
              tailscaleOnly = true;
              useACMEHost = "fry.neet.dev"; # Use wildcard cert
              forceSSL = true;
              locations."/" = config;
            };
          };
        mkVirtualHost = external: internal:
          mkHost external {
            proxyPass = internal;
            proxyWebsockets = true;
          };
        # Long generations stream slowly and image prompts are large.
        mkStreamingVirtualHost = external: internal:
          mkHost external {
            proxyPass = internal;
            extraConfig = ''
              proxy_buffering off;
              proxy_read_timeout 1h;
              client_max_body_size 100m;
            '';
          };
      in
      lib.mkMerge [
        (mkVirtualHost "chat.fry.neet.dev" "http://localhost:${toString config.services.open-webui.port}")
        (mkVirtualHost "hermes.fry.neet.dev" "http://${hermesWorkspaceIp}:9119")
        (mkVirtualHost "hermes-memories.fry.neet.dev" "http://${hermesWorkspaceIp}:9999")
        (mkVirtualHost "hooks.fry.neet.dev" "http://${hermesWorkspaceIp}:8644")
        (mkVirtualHost "kiln-duel.fry.neet.dev" "http://${testIncusWorkspaceIp}:${toString kilnDuelRelayPort}")
        (mkStreamingVirtualHost "llm.fry.neet.dev" "http://localhost:${toString config.services.llama-cpp.settings.port}")
      ];
  };

}
