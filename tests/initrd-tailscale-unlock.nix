# The boot unlock over Tailscale, end to end against a headscale control
# server: a machine sitting in its initrd joins a tailnet as its own node,
# comes back from nothing but the saved state (what /secret holds on a real
# machine), takes an ssh login over the tailnet that lands in the passphrase
# agent, and leaves no trace of the node behind once stage 2 runs.
{ pkgs }:
let
  # The throwaway key pairs nixpkgs keeps for its own initrd ssh test.
  keys = pkgs.path + "/nixos/tests/initrd-network-ssh";
  headscalePort = 8080;
in
pkgs.testers.runNixOSTest {
  name = "initrd-tailscale-unlock";

  nodes = {
    workstation = { pkgs, ... }: {
      services.headscale = {
        enable = true;
        address = "0.0.0.0";
        port = headscalePort;
        settings = {
          server_url = "http://workstation:${toString headscalePort}";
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
      services.tailscale.enable = true;
      environment.systemPackages = [ pkgs.headscale ];
    };

    target = { lib, ... }: {
      imports = [
        ../common/boot/initrd-tailscale.nix
        ../common/boot/remote-luks-unlock.nix
      ];

      testing.initrdBackdoor = true;
      # The harness and the unlock module each set this; either value will do.
      boot.initrd.systemd.settings.Manager.DefaultDeviceTimeoutSec = lib.mkForce "infinity";

      remoteLuksUnlock = {
        enable = true;
        tailscale.enable = true;
        sshHostKeys = [ (keys + "/ssh_host_ed25519_key") ];
        sshAuthorizedKeys = [ (lib.readFile (keys + "/id_ed25519.pub")) ];
      };

      # A real machine ships the state of an already enrolled node; here the
      # node enrolls from inside the initrd, starting from an empty store.
      boot.initrd.tailscale.stateFile = "${pkgs.writeText "empty-tailscaled-state" "{}"}";
    };
  };

  testScript = { nodes, ... }: ''
    control = "http://${nodes.workstation.networking.primaryIPAddress}:${toString headscalePort}"

    start_all()
    workstation.wait_for_unit("headscale.service")
    workstation.wait_for_open_port(${toString headscalePort})
    workstation.succeed("headscale users create test")
    authkey = workstation.succeed("headscale preauthkeys -u 1 create --reusable").strip()
    workstation.succeed(f"tailscale up --login-server {control} --auth-key {authkey}")

    # Stage 1: enroll with the prefs the seeding procedure saves.
    target.wait_for_unit("tailscaled.service")
    target.succeed(
        f"tailscale up --login-server {control} --auth-key {authkey}"
        " --hostname=target-initrd --netfilter-mode=off --accept-dns=false --accept-routes=false"
    )

    # Every real boot starts tailscaled with the state file and nothing else.
    target.succeed("systemctl restart tailscaled.service")
    address = target.wait_until_succeeds("tailscale ip -4").strip()

    workstation.wait_until_succeeds(f"tailscale ping --c 1 {address}")
    workstation.succeed("install -m 600 ${keys + "/id_ed25519"} /root/key")
    workstation.succeed(f"echo '{address} '$(cat ${keys + "/ssh_host_ed25519_key.pub"}) > /root/known_hosts")

    # The login shell is the passphrase agent, which waits for a prompt that
    # never comes here, so the session is cut short once it is open.
    # The first connection after tailscaled restarts can take 15 seconds.
    ssh_log = workstation.succeed(
        "timeout -s KILL 40 ssh -n -v -i /root/key -o UserKnownHostsFile=/root/known_hosts -o BatchMode=yes"
        f" root@{address} 2>&1 || true"
    )
    print(ssh_log)
    assert "Authenticated to" in ssh_log, "no ssh login to the initrd over the tailnet"

    # Stage 2 must start clean: no leftover device, no failed unit carried over.
    target.switch_root()
    target.wait_for_unit("multi-user.target")
    target.fail("ip link show tailscale0")
    target.fail("systemctl is-failed tailscaled.service")

    # Taking the node down must not wake the initrd's networkd through its
    # sockets: stage 2 would inherit the unit as running with no process.
    teardown = target.succeed(
        "journalctl -b -o cat _PID=1 | sed -n '/^Stopping Network Management/,/^Switching root/p'"
    )
    print(teardown)
    assert "Stopped Network Management" in teardown, "the initrd never stopped networkd"
    assert "Starting Network Management" not in teardown, "networkd came back before the root switch"
    assert "Closed Network Management Netlink Socket" in teardown, "networkd's netlink socket outlived the initrd"
    workstation.fail(f"tailscale ping --c 1 --timeout 5s {address}")
  '';
}
