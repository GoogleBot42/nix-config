# The tang gates and their initrd client against a headscale tailnet. A
# machine sitting in its initrd asks two gates to unwrap a clevis secret that
# needs both. A gate must refuse while the machine's own node answers on the
# tailnet, serve once it does not, refuse every node it has no pinned address
# for, and report each request; one gate alone must not be enough. No disk is
# involved: the secret stands in for a LUKS passphrase.
{ pkgs }:
let
  headscalePort = 8080;
  # headscale hands addresses out in the order nodes enrol.
  addresses = {
    gate = "100.64.0.1";
    machine = "100.64.0.2";
    initrd = "100.64.0.3";
    stranger = "100.64.0.4";
    gate2 = "100.64.0.5";
  };
  notifyLog = "/var/lib/ntfy-spool/log";

  tangGate = listenAddress: { pkgs, ... }: {
    imports = [ ../common/boot/tang-server.nix ];

    networking.firewall.trustedInterfaces = [ "tailscale0" ];
    services.tailscale.enable = true;
    environment.systemPackages = [ pkgs.clevis pkgs.curl ];

    services.tang-gate = {
      enable = true;
      inherit listenAddress;
      nodes.${addresses.initrd} = { host = "machine"; address = addresses.machine; };
      notify = pkgs.writeShellScript "record-notification" ''
        echo "$4 | $5" >> ${notifyLog}
      '';
      environmentFile = "${pkgs.writeText "empty-env" ""}";
    };
    systemd.tmpfiles.rules = [ "d /var/lib/ntfy-spool 0700 root root -" ];
  };
in
pkgs.testers.runNixOSTest {
  name = "tang-unlock";

  nodes = {
    gate2 = tangGate addresses.gate2;

    gate = { pkgs, ... }: {
      imports = [ (tangGate addresses.gate) ];

      services.headscale = {
        enable = true;
        address = "0.0.0.0";
        port = headscalePort;
        settings = {
          server_url = "http://gate:${toString headscalePort}";
          ip_prefixes = [ "100.64.0.0/10" ];
          derp.server = {
            enabled = true;
            region_id = 999;
            stun_listen_addr = "0.0.0.0:3478";
          };
          derp.urls = [ ];
          dns = {
            base_domain = "tailnet";
            override_local_dns = false;
          };
        };
      };
      networking.firewall.allowedTCPPorts = [ headscalePort ];
      networking.firewall.allowedUDPPorts = [ 3478 ];
      environment.systemPackages = [ pkgs.headscale ];
    };

    # The machine's own node, as it is once the machine has booted.
    machine = { services.tailscale.enable = true; };

    # Some other tailnet node the gate has no pin for.
    stranger = { pkgs, ... }: {
      services.tailscale.enable = true;
      environment.systemPackages = [ pkgs.curl ];
    };

    # The same machine waiting in its initrd.
    target = { lib, pkgs, ... }: {
      imports = [
        ../common/boot/initrd-tailscale.nix
        ../common/boot/clevis-unlock.nix
      ];

      testing.initrdBackdoor = true;
      boot.initrd.tailscale.stateFile = "${pkgs.writeText "empty-tailscaled-state" "{}"}";
      tangUnlock = {
        enable = true;
        gates = [ "http://${addresses.gate}:7500" "http://${addresses.gate2}:7500" ];
      };
    };
  };

  testScript = { nodes, ... }: ''
    control = "http://${nodes.gate.networking.primaryIPAddress}:${toString headscalePort}"
    gate_url = "http://${addresses.gate}:7500"
    gate2_url = "http://${addresses.gate2}:7500"

    def enrol(node, key, extra=""):
        node.succeed(f"tailscale up --login-server {control} --auth-key {key} {extra}")

    def notifications(server=None):
        return (server or gate).succeed("cat ${notifyLog} 2>/dev/null || true")

    import json
    import shlex

    start_all()
    gate.wait_for_unit("headscale.service")
    gate.wait_for_open_port(${toString headscalePort})
    gate.succeed("headscale users create test")
    key = gate.succeed("headscale preauthkeys -u 1 create --reusable").strip()
    initrd_key = gate.succeed("headscale preauthkeys -u 1 create --reusable --tags tag:initrd").strip()

    enrol(gate, key)
    machine.wait_for_unit("tailscaled.service")
    enrol(machine, key)
    target.wait_for_unit("tailscaled.service")
    enrol(target, initrd_key, "--hostname=machine-initrd --netfilter-mode=off --accept-dns=false --accept-routes=false")
    stranger.wait_for_unit("tailscaled.service")
    enrol(stranger, key)
    gate2.wait_for_unit("tailscaled.service")
    enrol(gate2, key)

    assert gate.succeed("tailscale ip -4").strip() == "${addresses.gate}"
    assert machine.succeed("tailscale ip -4").strip() == "${addresses.machine}"
    assert target.succeed("tailscale ip -4").strip() == "${addresses.initrd}"
    assert stranger.succeed("tailscale ip -4").strip() == "${addresses.stranger}"
    assert gate2.succeed("tailscale ip -4").strip() == "${addresses.gate2}"

    for server in (gate, gate2):
        server.wait_for_unit("tang-gate.service")
        server.wait_until_succeeds("tailscale ping --c 1 ${addresses.machine}")
        server.wait_until_succeeds("tailscale ping --c 1 ${addresses.initrd}")

    # A secret wrapped the way a LUKS passphrase is: both tang servers needed.
    pins = []
    for server, url in ((gate, gate_url), (gate2, gate2_url)):
        server.wait_until_succeeds("curl -sf http://127.0.0.1:7654/adv -o /tmp/adv.jws")
        pins.append({"url": url, "adv": json.loads(server.succeed("cat /tmp/adv.jws"))})
    policy = json.dumps({"t": 2, "pins": {"tang": pins}})
    jwe = gate.succeed(f"echo -n hunter2 | clevis encrypt sss {shlex.quote(policy)}").strip()
    target.succeed(f"echo -n '{jwe}' > /tmp/secret.jwe")

    # The initrd finds the gates with the unit a real boot waits on.
    target.succeed("systemctl start tang-gate-online.service")
    target.succeed("command -v sleep")

    with subtest("refused while the machine itself is up"):
        target.fail("clevis decrypt < /tmp/secret.jwe")
        log = notifications()
        assert "REFUSED the initrd of machine" in log and "machine answers on the tailnet" in log, log

    with subtest("a node without a pin is refused, whatever it calls itself"):
        stranger.succeed("tailscale set --hostname=machine-initrd")
        code = stranger.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' -X POST {gate_url}/rec/abc").strip()
        assert code == "403", code
        assert "not the initrd node of any machine" in notifications(), notifications()
        assert stranger.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' {gate_url}/adv").strip() == "200"
        assert stranger.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' {gate_url}/").strip() == "404"

    with subtest("served once the machine is off the tailnet"):
        machine.succeed("systemctl stop tailscaled.service")
        for server in (gate, gate2):
            server.wait_until_fails("tailscale ping --c 1 --timeout 3s ${addresses.machine}")
        secret = target.succeed("clevis decrypt < /tmp/secret.jwe")
        assert secret == "hunter2", secret
        for server in (gate, gate2):
            assert "served the initrd of machine" in notifications(server), notifications(server)

    with subtest("one tang server alone is not enough"):
        gate2.succeed("systemctl stop tang-gate.service")
        target.fail("clevis decrypt < /tmp/secret.jwe")
        gate2.succeed("systemctl start tang-gate.service")
        gate2.wait_for_open_port(7500, "${addresses.gate2}")
        assert target.succeed("clevis decrypt < /tmp/secret.jwe") == "hunter2"

    with subtest("refused again when the machine is back"):
        machine.succeed("systemctl start tailscaled.service")
        for server in (gate, gate2):
            server.wait_until_succeeds("tailscale ping --c 1 ${addresses.machine}")
        target.fail("clevis decrypt < /tmp/secret.jwe")

    print(notifications())
  '';
}
