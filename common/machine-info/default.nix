# Gathers info about each machine to constuct overall configuration
# Ex: Each machine already trusts each others SSH fingerprint already

{ config, lib, ... }:

let
  machines = config.machines.hosts;

  hostOptionsSubmoduleType = lib.types.submodule {
    options = {
      hostNames = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        description = ''
          List of hostnames for this machine. The first one is the default so it is the target of deployments.
          Used for automatically trusting hosts for ssh connections.
        '';
      };
      arch = lib.mkOption {
        type = lib.types.enum [ "x86_64-linux" "aarch64-linux" ];
        description = ''
          The architecture of this machine.
        '';
      };
      systemRoles = lib.mkOption {
        type = lib.types.listOf lib.types.str; # TODO: maybe use an enum?
        description = ''
          The set of roles this machine holds. Affects secrets available. (TODO add service config as well using this info)
        '';
      };
      hostKey = lib.mkOption {
        type = lib.types.str;
        description = ''
          The ssh-mldsa44-ed25519 host key of this machine. Pinned in known_hosts on every machine.
        '';
      };
      ageKey = lib.mkOption {
        type = lib.types.str;
        description = ''
          The post-quantum age recipient (age-keygen -pq) of this machine's
          /etc/age/host-identity. agenix secrets are encrypted to it.
        '';
      };
      remoteUnlock = lib.mkOption {
        default = null;
        type = lib.types.nullOr (lib.types.submodule {
          options = {

            hostKey = lib.mkOption {
              type = lib.types.str;
              description = ''
                The ssh-mldsa44-ed25519 host key of the initrd ssh server (/secret/ssh_host_mldsa44_ed25519_key), used for luks boot unlocking only.
              '';
            };

            clearnetHost = lib.mkOption {
              default = null;
              type = lib.types.nullOr lib.types.str;
              description = ''
                The hostname resolvable over clearnet used to luks boot unlock this machine
              '';
            };

            tailscaleIP = lib.mkOption {
              default = null;
              type = lib.types.nullOr lib.types.str;
              description = ''
                The tailnet (100.x) address of this machine's initrd node. The tang gates know the node by this address alone.
              '';
            };

            tailscaleHost = lib.mkOption {
              default = null;
              type = lib.types.nullOr lib.types.str;
              description = ''
                The tailnet name of this machine's initrd node ("<host>-initrd"), used to luks boot unlock it over Tailscale.
                Setting it puts that node in the initrd, which needs its seeded state on the machine first (see the initrd-tailscale-unlock skill).
              '';
            };

          };
        });
      };
      publicIP = lib.mkOption {
        default = null;
        type = lib.types.nullOr lib.types.str;
        description = ''
          The static public IP address of this machine, if it has one.
        '';
      };
      tailscaleIP = lib.mkOption {
        default = null;
        type = lib.types.nullOr lib.types.str;
        description = ''
          The tailnet (100.x) address of this machine's own node. Used where MagicDNS is not available, such as the initrd, and by the tang gates to tell whether the machine is up.
        '';
      };
      userKeys = lib.mkOption {
        default = [ ];
        type = lib.types.listOf lib.types.str;
        description = ''
          The list of user keys. Each key here can be used to log into all other systems as `googlebot`.

          TODO: consider auto populating other programs that use ssh keys such as gitea
        '';
      };
      deployKeys = lib.mkOption {
        default = [ ];
        type = lib.types.listOf lib.types.str;
        description = ''
          The list of deployment keys. Each key here can be used to log into all other systems as `root`.
        '';
      };
      configurationPath = lib.mkOption {
        type = lib.types.path;
        description = ''
          The path to this machine's configuration directory.
        '';
      };
    };
  };
in
{
  imports = [
    ./ssh.nix
    ./age.nix
    ./roles.nix
  ];

  options.machines = {
    hosts = lib.mkOption {
      type = lib.types.attrsOf hostOptionsSubmoduleType;
    };
  };

  options.thisMachine.config = lib.mkOption {
    # For ease of use, a direct copy of the host config from machines.hosts.${hostName}
    type = hostOptionsSubmoduleType;
  };

  config = {
    assertions = (lib.concatLists (lib.mapAttrsToList
      (
        name: cfg: [
          {
            assertion = builtins.length cfg.hostNames > 0;
            message = ''
              Error with config for ${name}
              There must be at least one hostname.
            '';
          }
          {
            assertion = builtins.length cfg.systemRoles > 0;
            message = ''
              Error with config for ${name}
              There must be at least one system role.
            '';
          }
          {
            assertion = cfg.remoteUnlock == null || cfg.remoteUnlock.hostKey != cfg.hostKey;
            message = ''
              Error with config for ${name}
              Unlock hostkey and hostkey cannot be the same because unlock hostkey is in /boot, unencrypted.
            '';
          }
          {
            assertion = cfg.remoteUnlock == null || (cfg.remoteUnlock.clearnetHost != null || cfg.remoteUnlock.tailscaleHost != null);
            message = ''
              Error with config for ${name}
              At least one of clearnet host or tailscale host must be defined.
            '';
          }
          {
            assertion = cfg.remoteUnlock == null || cfg.remoteUnlock.clearnetHost == null || builtins.elem cfg.remoteUnlock.clearnetHost cfg.hostNames == false;
            message = ''
              Error with config for ${name}
              Clearnet unlock hostname cannot be in the list of hostnames for security reasons.
            '';
          }
          {
            assertion = cfg.remoteUnlock == null || cfg.remoteUnlock.tailscaleHost == null || builtins.elem cfg.remoteUnlock.tailscaleHost cfg.hostNames == false;
            message = ''
              Error with config for ${name}
              Tailscale unlock hostname cannot be in the list of hostnames: the initrd is a tailnet node of its own.
            '';
          }
          {
            assertion = builtins.elem "personal" cfg.systemRoles || builtins.length cfg.userKeys == 0;
            message = ''
              Error with config for ${name}
              There must be at least one userkey defined for personal machines.
            '';
          }
          {
            assertion = builtins.elem "deploy" cfg.systemRoles || builtins.length cfg.deployKeys == 0;
            message = ''
              Error with config for ${name}
              Only deploy machines are allowed to have deploy keys for security reasons.
            '';
          }
        ]
      )
      machines));

    # Set per machine properties automatically using each of their `properties.nix` files respectively
    machines.hosts =
      let
        properties = dir: lib.concatMapAttrs
          (name: path: {
            ${name} =
              import path
              //
              { configurationPath = builtins.dirOf path; };
          })
          (propertiesFiles dir);
        propertiesFiles = dir:
          lib.foldl (lib.mergeAttrs) { } (propertiesFiles' dir);
        propertiesFiles' = dir:
          let
            propFiles = lib.filter (p: baseNameOf p == "properties.nix") (lib.filesystem.listFilesRecursive dir);
            dirName = path: builtins.baseNameOf (builtins.dirOf path);
          in
          builtins.map (p: { "${dirName p}" = p; }) propFiles;
      in
      properties ../../machines;

    # Don't try to evaluate "thisMachine" when reflecting using moduleless.nix.
    # When evaluated by moduleless.nix this will fail due to networking.hostName not
    # existing. This is because moduleless.nix is not intended for reflection from the
    # perspective of a perticular machine but is instead intended for reflecting on
    # the properties of all machines as a whole system.
    thisMachine.config = config.machines.hosts.${config.networking.hostName};

    # SSH keys held in KeePassXC and served through its ssh-agent integration.
    machines.ssh.userKeys = [
      "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVA4bhSO5XBCfGF+0w2YKOINRLJaunwMh2acsiDgBVDJbSYskxdUrb3XLplFNA6WZfkBCi4ZXrDLA5rQ81gFyBoVv3DV5nUJwNURj+z/qyN5VyZx1I9ei+U/XMdBXykVMmZxu628YDtjTDKVb6OFXhV3RoulZi0zKtaJajPuw4uV1kHMaT8Z46lb2axqZjen+J1QgGazRodzzRbUn6LOXnZBMPqKskaWJqUj6EGqmjIZ/bNxNeXh8fr7Ih+XgIz5I52I+hsht9W5zc+naKmRCAq77Dizw70VfwaFREU9c0LcsOjiWzHdGCdy3BsPsn1Zs0Qkzm39rkOJlH0NU4YsMSEvi+BmVWWaRZj/qvC26kweEtI+Yp3pUE79HUQlCTPhzN34mzSQjw7ZHZ30vh8Jwm8JEc7Sf/F3Lc4HX4FDBJCev0o/u+yV1y2DcZBWip9AnuCcefduE8ZqvMhvS3zlOxpjDvAvdGC59rvxKyt9MTIIMRw20/64fdpoYziKJT54Yndjgz6R6f57twReiTm0kLlX4J3iX8O1bxLUuoWy5qkQLkqF9saYcU7lWAU0wtcY7kOJcvIBGG7arpTSwWWfrDQ2FO0sBTOSkIjVoynMvm6NXJsZMbaMpJdSi4N9+wze95w2Dc3Pkm+oLgkFjGLJHi3sx7LrEWoOpdp6ti2Fxci0m9GCwJyU3IQFjgJ0WTFd8fdZ+kfTauVKt7P0U/4oWHuUv19i6ZothETzwu3PFz08+gT5nKux1K9hJxndhoxZqMe+NRVPcfSQwsbrFOElwdihZlycHXC+5R59tIcpVUv3YZslR8asb9j91lyg6rz7o9op6XwcQaubjikn4t/f3q8nYOr9VQjTKOAhrsfbB7cZqdSa/yPfGzyuuKS/hr+wnBwLLGJOueSB+LWDFGgKxjjdHW2PZz3WY1phv9yQL2KYmAXNiGdVk73hIq1SLrq+gcdrKaI9B+gak3Nl1t3tpEiJm+A0Pu1njd5aAuDdY78B0Sho0UyANz3pesLpRUl57/5KGwnCfa6CZLdhYgfgoj66MY0rRP3yY5Q43B4M+MM4Ym4Tmr2DV43kqF9urhvS3GJhmN/8ycOLqwbkPNVSoRIiMjhkDE/n3c5F0byJdqMXSIN5AN6y2/0cgMvcUqt6EAZ/YRmZNt2QltU7nxJJp6ksReOZmkKMBTTHsZSOd6krH6ralhm+8qFVer2UFHFGJSIwvG5qI1wagDC/Gl86Ii7kuNV5Q6yNxyYozfjJgSKUaD+ATidKODMrAEKioJiutm1aLcgLckIEJEdgQR+PoE4RL6OQdgujbROp8s0yZRKHZAeodzrg31XTxz3svxzayKgQnvcK8laBWhpmJW+Gtxe624TrvaL/bjZWXOkOamh2l/vlFNP6zdFaa/x77yUzxnEi5hcG+OEMIHXoDRv02bdyQKsYMFC5LT3xiVJ4kMwaG4nCUdk/wokBT+JiipHu3yVCehXKaKex1FDXvLSbAulosWQN+GO1HYt5gwchb07M1WGWHrW6r+kGOeAcf4863ss0QSDgO440Z+hkxXoC4mcBw+yNt0G8c/7+47xugPk9yRuhyNQH93vVkEpHysq8znIZGVUUu78Nkz7guIuv3sVRkFqMlGAMNxa3wuERf+ejp+RPEgskv9+b4LKeUwYF/kb62dIgYAEXrTeT4NEROI21Xf2bomEbNslkJgsaOpCoRvzf8Hc9w8wC15RoDs/K5FOwXlc4omOK0AMpC5tzqBBK9zX3EDi8vQ7Zc1jFEMD213oXQ5iTPaO8D2Pz2NB7/NO"
    ];
    machines.ssh.deployKeys = [
      "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVAy2wrtwEt8/qWhbcabdIDMrHx3xLhz/1bnqS1zcaWPExF3SuTNjAlcQh6QFmpV8nnxetGqHhXBRr3w6LRegtzouuw+6FvIDpUfCVxcoN/+L371lG8pc8pd6yrKPPGrH/ypuVpwnICnBYMwgYr3FKiMRaqgXCKKy0lgTVRo+p66J7zn29CLmDtuK0f3ZeUWBasTeLLEd52muS4C++Ut24BcrDTswjpYDCjyecrTirMObdqIE52WFDT8KIFP52rsuMqN1HJ5ai/nBqFkHpqGbrMhuR3oPyLPgJd6sKDcMZm0BxfwLAvsbt7V/OpjT/2CsMXe8tWEW/9Dcnmf2F2nlv0NZKaEfG8zxEaA387RdaylTFuvhX/4NzUfOyBtwZrW/6qZb7ie3dmpQe75CAtEk8YBE0IcZ2/bmelA1dJRaZT/Y/AESJfUBKaWrN62mV6dD2sY5j6MRK1jcR865LlsFCq7psYN4HqMYGh3iqoIWsdPnS2hbKX9BfPCHO8mLwNKJcb3oBgBxj7YcrcriQQO50BIcz7Qxbq6scPkvty60hXwZAEkuGjKLcF1zRxJChSBKx9ACp5fnSWwpLjGNQMMTEym9CqI634TG9UOobfEFyZtc5K8p/DZ1juMI36HJsZF25WsFxlwK2ijaiEmO86ZjjgYHq1ubpcg+kMexvZ25f6qmex+UVxyIWO1/SiBOaIFGplKjQ/2ahzX9C1DICuwvyFlmUzMZJM8QAs/xY6yaDmhkT2E6QAUrb8D589VYiaWMUBb1Vinsea8iddS2q8DYrPToEE/KZ3/DmGq9Y1ic76rIdKwgRvWmBjCYG6cceBm2OzWGlirJawVfC4ptMfRf6Goq7Q0Vr59Tuxl9YR49elKw1caKFP5bczg2FA3CfYe8FGw0RX/rJeeYg7UzbN67d2Ez5so8rkSrVWRgJyKdDZ4ehDfyUv0ZO3+7hhDG0a1wZ9ILDCaI5YLnNf7DVraYsoydYiSmPf7zEuPJT6FCUC6l4p4S5Zj8rQBtbSifRjqTRiEGgcSDuiIZs6ebHxXcY0Ii9gZLSBjU3hQNyXA3plFwE9myK0Crt1DQ91i8BvM5ZSGLB/wNLsUedQkvUf4Z4/FR85AOZoppLA3TNo/NuuBR0Mj9LqKN7YBO82nVmwC8MymEEsx/uzXG3goG6Lq9pgvq7KhenGQp1HwRVgRkuD/Mc0GLA4dJnFeEZFFmBASngU/N6kNvWlbOXzDPF1O3guHQGhiUfy26htqhB617VYt91X31DiF40ILks8kR7rCQ9rVazeDFAj+WVyl0TZOydcTJJRI2cB2rqFIew9zY9LyN79tx4c3Xs9q2+slVbXwjqPEQleckjmd1OGmiubM421npR+oFzAeaH5wOvaamJqArmzx32fvsmGIBIzr3RoYyh3Hzx9LPjscNQztaQYzB4IeCTcYXhs+xKT8RgCbWXM5qjisWX/lqx2N52jelgL4LKsEM1oP/Hp/LYH3hd6jcm7diBRnqbAZHMC+PCXPW4fNPp2fTGXfzcNOAuTQXLV74e9WwDCigYMMIonTfPAPCOZPmsivqYhfPJKEbJRJFu4kvllrOSAhNEoQo5PfvRlDL2BNGy1Eh6DYq++G51fshfIb9QGxE3tYVcxNt/D8Nz6VmGca8Y3QcrOSYvS1O3OABm0GoD+IGYdKoPl/K0bzgoBzQej8Uhm8h5dNfhQLs2R7FMk4/wWLitek5S6Gbz1/Qemm1Y40jpmmQh8hHBCvtEugG5gXVgyZ944TOcr6WSoB9i/bMEjeS/tZU2vHMLfxhz/"
    ];
  };
}
