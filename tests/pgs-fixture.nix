# What the pgs tests share: a machine that runs this repo's pgs module, and
# the script that fills it. Two users, three projects; every file holds a
# marker that tests/pgs-isolation.py knows.
#
#   static-1 (site)   www/    the one site that may be served
#                     draft/  another project of the same user
#   static-2 (other)  private/
{ pkgs }:
{
  module = { config, lib, pkgs, ... }: {
    imports = [ ../common/server/pgs.nix ../common/server/nginx.nix ];

    options.backup.group = lib.mkOption { type = lib.types.attrs; default = { }; };
    options.age.secrets = lib.mkOption { type = lib.types.attrs; default = { }; };

    config = {
      services.pgs = {
        enable = true;
        domain = "sites.test";
      };
      # pgs logs several lines for every request, and the guest's console
      # is slow enough to make thousands of requests take minutes.
      systemd.services.pgs.serviceConfig.StandardOutput = "null";
      systemd.services.pgs.serviceConfig.StandardError = "null";
      environment.systemPackages = [ config.services.pgs.package pkgs.python3 ];
      environment.etc."pgs-isolation.py".source = ./pgs-isolation.py;
    };
  };

  # The bucket numbers are the order the users are made in.
  fill = ''
    machine.wait_for_unit("pgs.service")
    machine.wait_for_open_port(2222)
    machine.wait_for_open_port(3005)

    machine.succeed(
        "mkdir -p /root/up/td && cd /root/up"
        " && echo MARKER-SITE-INDEX > index.html && echo MARKER-SITE-TD > td/index.html"
        " && echo MARKER-OTHER-PROJECT > draft.html"
        " && echo MARKER-OTHER-USER > private.html && echo MARKER-OTHER-USER > notes.txt"
    )
    environment = machine.succeed("systemctl show pgs.service -p Environment --value").strip()
    scp = "scp -P 2222 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
    for user in ["site", "other"]:
        machine.succeed(f"ssh-keygen -q -t ed25519 -N ''' -f /root/{user}")
        machine.succeed(f"cd /var/lib/pgs && runuser -u pgs -- env {environment} pgs init {user} \"$(cat /root/{user}.pub)\"")
    machine.succeed(f"cd /root/up && {scp} -i /root/site -r index.html td site@127.0.0.1:/www/")
    machine.succeed(f"cd /root/up && {scp} -i /root/site draft.html site@127.0.0.1:/draft/index.html")
    machine.succeed(f"cd /root/up && {scp} -i /root/other private.html other@127.0.0.1:/private/index.html")
    machine.succeed(f"cd /root/up && {scp} -i /root/other notes.txt other@127.0.0.1:/private/notes.txt")
    machine.succeed("grep -q MARKER-OTHER-USER /var/lib/pgs/storage/static-2/private/notes.txt")
    machine.succeed("grep -q MARKER-OTHER-PROJECT /var/lib/pgs/storage/static-1/draft/index.html")
  '';
}
