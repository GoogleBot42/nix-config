# The relay as kif runs it (services.kiln-relay): reached only through nginx
# under /ws/, by the pages of its own host, for the games named, within the
# limits of one address; and confined as a service.
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "kiln-relay";

  nodes.machine = {
    imports = [ ../common/server/kiln-relay.nix ];
    services.kiln-relay = {
      enable = true;
      host = "kiln.test";
      games = [ "kilnkeeper" ];
    };
    services.nginx = {
      enable = true;
      recommendedProxySettings = true;
      virtualHosts."kiln.test" = { };
    };
    networking.firewall.allowedTCPPorts = [ 80 ];
  };

  nodes.stranger = { nodes, pkgs, ... }: {
    environment.systemPackages = [
      (pkgs.python3.withPackages (python: [ python.websockets ]))
      pkgs.netcat
    ];
    environment.etc."kiln-relay.py".source = ./kiln-relay.py;
    networking.hosts.${nodes.machine.networking.primaryIPAddress} = [ "kiln.test" ];
  };

  testScript = ''
    start_all()
    machine.wait_for_unit("kiln-relay.service")
    machine.wait_for_open_port(7878)
    machine.wait_for_open_port(80)
    stranger.wait_for_unit("multi-user.target")

    # Only nginx reaches the relay.
    stranger.fail("nc -z -w 3 machine 7878")
    print(stranger.succeed("python3 -I /etc/kiln-relay.py"))

    # What the service may do on the machine.
    print(machine.succeed("systemd-analyze security kiln-relay.service --threshold=20 | tail -n 3"))
    machine.succeed("systemctl is-active kiln-relay.service")
  '';
}
