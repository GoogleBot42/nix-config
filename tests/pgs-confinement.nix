# pgs must serve a site nothing but its own project, whatever path is asked
# for: not another project, not another user's, not pgs's database or host
# key, not the machine's files. Asked of pgs itself, with no proxy in front.
{ pkgs }:
let
  fixture = import ./pgs-fixture.nix { inherit pkgs; };
in
pkgs.testers.runNixOSTest {
  name = "pgs-confinement";

  nodes.machine = fixture.module;

  testScript = ''
    ${fixture.fill}

    # Every site still serves itself.
    for site, marker in [("site-www", "MARKER-SITE-INDEX"), ("site-draft", "MARKER-OTHER-PROJECT"), ("other-private", "MARKER-OTHER-USER")]:
        machine.succeed(f"curl -sf -H 'Host: {site}.sites.test' http://127.0.0.1:3005/ | grep -q {marker}")

    print(machine.succeed("python3 -I /etc/pgs-isolation.py 127.0.0.1 3005 --site site-www.sites.test"))

    # An upload cannot leave its bucket either.
    scp = "scp -P 2222 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i /root/site"
    machine.execute(f"cd /root/up && {scp} index.html 'site@127.0.0.1:/www/../../static-2/private/planted.html'")
    machine.execute(f"cd /root/up && {scp} index.html 'site@127.0.0.1:/../../planted.html'")
    machine.succeed("test -z \"$(find /var/lib/pgs -name planted.html -not -path '/var/lib/pgs/storage/static-1/*')\"")
  '';
}
