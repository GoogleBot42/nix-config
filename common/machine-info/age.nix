{ config, lib, ... }:

let
  machines = config.machines;
in
{
  options.machines.age = {
    userKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = ''
        User age recipients aggregated from all machines.
      '';
    };

    hostKeysByRole = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      description = ''
        Machine age recipients divided into their roles.
      '';
    };
  };

  config = {
    machines.age.userKeys = lib.concatMap (cfg: cfg.userAgeKeys) (builtins.attrValues machines.hosts);

    machines.age.hostKeysByRole = lib.mapAttrs
      (role: hosts: builtins.map (host: machines.hosts.${host}.ageKey) hosts)
      machines.withRole;
  };
}
