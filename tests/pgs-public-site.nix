# A pgs project served to the internet (services.pgs.publicSites) must be the
# only thing a stranger gets: whatever Host, path, method or header is sent
# to the public address, no other site on the same pgs answers, nor pgs's own
# pages, nor the machine. The other sites stay where they were, on the
# tailnet address.
{ pkgs }:
let
  fixture = import ./pgs-fixture.nix { inherit pkgs; };

  # Stands for the tailnet address of the machine.
  tailnetAddress = "100.64.0.1";

  certificate = pkgs.runCommand "pgs-public-site-certificate" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
      -subj "/CN=kiln.test" -addext "subjectAltName=DNS:kiln.test,DNS:sites.test,DNS:*.sites.test" \
      -keyout $out/key.pem -out $out/cert.pem
  '';
  ownCertificate = { lib, ... }: {
    enableACME = lib.mkForce false;
    sslCertificate = "${certificate}/cert.pem";
    sslCertificateKey = "${certificate}/key.pem";
  };
in
pkgs.testers.runNixOSTest {
  name = "pgs-public-site";

  nodes.machine = { lib, ... }: {
    imports = [ fixture.module ];

    services.pgs = {
      nginx.enable = true;
      nginx.useACMEHost = null;
      publicSites."kiln.test" = { user = "site"; project = "www"; };
    };
    services.nginx = {
      tailscaleListenAddress = tailnetAddress;
      virtualHosts = lib.genAttrs [ "kiln.test" "sites.test" "*.sites.test" ] (_: ownCertificate { inherit lib; });
    };
    # Only to satisfy the module: nothing joins a tailnet here.
    services.tailscale.enable = true;
    networking.interfaces.lo.ipv4.addresses = [{ address = tailnetAddress; prefixLength = 32; }];
  };

  nodes.stranger = { pkgs, ... }: {
    # One connection a request: connection tracking would fill and stall the run.
    networking.firewall.enable = false;
    environment.systemPackages = [ pkgs.python3 pkgs.curl pkgs.netcat ];
    environment.etc."pgs-isolation.py".source = ./pgs-isolation.py;
  };

  testScript = ''
    start_all()
    ${fixture.fill}
    machine.wait_for_unit("nginx.service")
    machine.wait_for_open_port(443)
    stranger.wait_for_unit("multi-user.target")

    # On the tailnet address every site answers, as before.
    for site, marker in [("site-www", "MARKER-SITE-INDEX"), ("site-draft", "MARKER-OTHER-PROJECT"), ("other-private", "MARKER-OTHER-USER")]:
        machine.succeed(f"curl -skf --resolve {site}.sites.test:443:${tailnetAddress} https://{site}.sites.test/ | grep -q {marker}")

    # A stranger gets the one site, compressed where it asks for that...
    stranger.succeed("curl -skf --resolve kiln.test:443:$(getent hosts machine | cut -d' ' -f1) https://kiln.test/td/ | grep -q MARKER-SITE-TD")
    # ...and reaches neither pgs nor its upload port without the proxy.
    stranger.fail("nc -z -w 3 machine 3005")
    stranger.fail("nc -z -w 3 machine 2222")

    print(stranger.succeed(
        "python3 -I /etc/pgs-isolation.py machine 443 --tls --site kiln.test --pgs-domain sites.test"
        " --other other-private --other site-draft"
    ))
    # The same without TLS: the redirect to https must not leak either.
    print(stranger.succeed(
        "python3 -I /etc/pgs-isolation.py machine 80 --site kiln.test --pgs-domain sites.test"
        " --other other-private --other site-draft --redirected"
    ))
  '';
}
