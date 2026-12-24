{ config, lib, ... }:

{
  imports = [ ./network/tailnet-domain.nix ];

  programs.ssh.knownHosts = lib.filterAttrs (n: v: v != null) (lib.concatMapAttrs
    (host: cfg: {
      ${host} = {
        hostNames = cfg.hostNames;
        publicKey = cfg.hostKey;
      };
      "${host}-remote-unlock" =
        if cfg.remoteUnlock != null then {
          hostNames = builtins.filter (h: h != null) [ cfg.remoteUnlock.clearnetHost ]
            ++ lib.optionals (cfg.remoteUnlock.tailscaleHost != null) [
            cfg.remoteUnlock.tailscaleHost
            "${cfg.remoteUnlock.tailscaleHost}.${config.services.tailscale.tailnetDomain}"
          ];
          publicKey = cfg.remoteUnlock.hostKey;
        } else null;
    })
    config.machines.hosts);

  # prebuilt cmds for easy ssh LUKS unlock
  environment.shellAliases =
    let
      unlockHosts = unlockType: lib.concatMapAttrs
        (host: cfg:
          if cfg.remoteUnlock != null && cfg.remoteUnlock.${unlockType} != null then {
            ${host} = cfg.remoteUnlock.${unlockType};
          } else { })
        config.machines.hosts;
    in
    lib.concatMapAttrs (host: addr: { "unlock_${host}" = "ssh root@${addr}"; }) (unlockHosts "tailscaleHost")
    //
    lib.concatMapAttrs (host: addr: { "unlock-over-clearnet_${host}" = "ssh root@${addr}"; }) (unlockHosts "clearnetHost");
}
