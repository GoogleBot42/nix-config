# What the pgs tests share: a machine that runs this repo's pgs module, and
# the script that fills it. Two users, three projects; every file holds a
# marker that tests/pgs-isolation.py knows.
#
#   static-1 (other)  private/
#   static-2 (site)   www/    the one site that may be served
#                     draft/  another project of the same user
{ pkgs }:
let
  keys = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;
in
{
  module = { config, lib, pkgs, ... }: {
    imports = [ ../common/server/pgs.nix ../common/server/nginx.nix ];

    options.backup.group = lib.mkOption { type = lib.types.attrs; default = { }; };
    options.age.secrets = lib.mkOption { type = lib.types.attrs; default = { }; };

    config = {
      services.pgs = {
        enable = true;
        domain = "sites.test";
        # The bucket numbers are the order the users are made in: by name.
        initialUsers.other = [ keys.snakeOilPublicKey ];
        initialUsers.site = [ keys.snakeOilEd25519PublicKey ];
      };
      # pgs logs several lines for every request, and the guest's console
      # is slow enough to make thousands of requests take minutes.
      systemd.services.pgs.serviceConfig.StandardOutput = "null";
      systemd.services.pgs.serviceConfig.StandardError = "null";
      environment.systemPackages = [ config.services.pgs.package pkgs.python3 ];
      environment.etc."pgs-isolation.py".source = ./pgs-isolation.py;
    };
  };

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
    scp = "scp -P 2222 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
    machine.succeed("install -m 600 ${keys.snakeOilEd25519PrivateKey} /root/site")
    machine.succeed("install -m 600 ${keys.snakeOilPrivateKey} /root/other")
    machine.succeed(f"cd /root/up && {scp} -i /root/site -r index.html td site@127.0.0.1:/www/")
    machine.succeed(f"cd /root/up && {scp} -i /root/site draft.html site@127.0.0.1:/draft/index.html")
    machine.succeed(f"cd /root/up && {scp} -i /root/other private.html other@127.0.0.1:/private/index.html")
    machine.succeed(f"cd /root/up && {scp} -i /root/other notes.txt other@127.0.0.1:/private/notes.txt")
    machine.succeed("grep -q MARKER-OTHER-USER /var/lib/pgs/storage/static-1/private/notes.txt")
    machine.succeed("grep -q MARKER-OTHER-PROJECT /var/lib/pgs/storage/static-2/draft/index.html")
  '';
}
