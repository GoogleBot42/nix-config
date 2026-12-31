# Every way sites are published to pgs must keep working across an update of
# it, for a user that is not the first one: that user is the only one `pgs
# init` itself gives any rights.
{ pkgs }:
let
  fixture = import ./pgs-fixture.nix { inherit pkgs; };
  MiB = 1024 * 1024;
in
pkgs.testers.runNixOSTest {
  name = "pgs-uploads";

  nodes.machine = {
    imports = [ fixture.module ];
    # Above pgs's own limit of 10 MB a file, so that the option is what counts.
    services.pgs.maxAssetSize = 12 * MiB;
    environment.systemPackages = [ pkgs.rsync ];
  };

  testScript = ''
    ${fixture.fill}

    # pgs drops what it cached of a site within five seconds of an upload.
    def served(project, path, text):
        machine.wait_until_succeeds(f"curl -sf -H 'Host: site-{project}.sites.test' http://127.0.0.1:3005/{path} | grep -q {text}", timeout=15)

    def missing(project, path):
        machine.wait_until_fails(f"curl -sf -H 'Host: site-{project}.sites.test' http://127.0.0.1:3005/{path}", timeout=15)

    with subtest("scp of files and directories, then again over them"):
        machine.succeed("mkdir -p /root/app/pkg && cd /root/app && echo one > index.html && echo module > pkg/app.wasm")
        for text in ["one", "two"]:
            machine.succeed(f"cd /root/app && echo {text} > index.html && {scp} -i /root/site -r index.html pkg site@127.0.0.1:/app/")
            served("app", "", text)
            served("app", "pkg/app.wasm", "module")

    with subtest("rsync --delete with the ed25519 host key pinned"):
        machine.succeed("echo \"[127.0.0.1]:2222 $(cut -d' ' -f1,2 /var/lib/pgs/ssh_data/term_info_ed25519.pub)\" > /root/pinned")
        ssh = "ssh -p 2222 -i /root/site -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/root/pinned"
        rsync = f"rsync -r --delete -e '{ssh}' /root/dist/ site@127.0.0.1:/games/"
        machine.succeed("mkdir -p /root/dist/td /root/dist/old && cd /root/dist && echo first > index.html && echo td > td/index.html && echo old > old/index.html")
        machine.succeed(rsync)
        served("games", "", "first")
        served("games", "old/", "old")
        # The same size; rsync tells such a file apart by its time, in seconds.
        machine.succeed("cd /root/dist && echo again > index.html && touch -d @2000000000 index.html && rm -r old")
        machine.succeed(rsync)
        served("games", "", "again")
        served("games", "td/", "td")
        missing("games", "old/index.html")
        served("app", "", "two")

    with subtest("sftp"):
        sftp = "sftp -P 2222 -i /root/site -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -b - site@127.0.0.1"
        machine.succeed(f"cd /root/app && echo 'put index.html /app/sftp.html' | {sftp}")
        served("app", "sftp.html", "two")
        machine.succeed(f"echo 'rm /app/sftp.html' | {sftp}")
        missing("app", "sftp.html")

    with subtest("the size limit is the option's"):
        machine.succeed("head -c ${toString (11 * MiB)} /dev/urandom > /root/app/large.bin && head -c ${toString (13 * MiB)} /dev/urandom > /root/app/larger.bin")
        machine.succeed(f"cd /root/app && {scp} -i /root/site large.bin site@127.0.0.1:/app/")
        machine.succeed("curl -sf -H 'Host: site-app.sites.test' http://127.0.0.1:3005/large.bin | cmp - /root/app/large.bin")
        machine.execute(f"cd /root/app && {scp} -i /root/site larger.bin site@127.0.0.1:/app/")
        missing("app", "larger.bin")

    with subtest("the command line, and a restart"):
        t.assertIn("games", machine.succeed(f"{ssh} site@127.0.0.1 ls"))
        machine.succeed("systemctl restart pgs-init-users.service pgs.service")
        machine.wait_for_open_port(2222)
        machine.wait_for_open_port(3005)
        machine.succeed(rsync)
        served("games", "", "again")
  '';
}
