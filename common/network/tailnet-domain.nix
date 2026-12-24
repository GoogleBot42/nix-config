{ lib, ... }:

# Declared apart from tailscale.nix so that a module which only needs the name
# (ssh.nix, also used by the ephemeral images) does not pull in Tailscale.
{
  options.services.tailscale.tailnetDomain = lib.mkOption {
    type = lib.types.str;
    default = "koi-bebop.ts.net";
    description = "MagicDNS domain of the tailnet every machine joins.";
  };
}
