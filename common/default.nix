{ config, pkgs, lib, ... }:

{
  imports = [
    ./backups.nix
    ./binary-cache.nix
    ./flakes.nix
    ./auto-update.nix
    ./ntfy
    ./node-exporter.nix
    ./bcachefs-metrics.nix
    ./dnsmasq-metrics.nix
    ./bcachefs-reconcile-kick.nix
    ./shell.nix
    ./network
    ./boot
    ./server
    ./pc
    ./machine-info
    ./nix-builder.nix
    ./ssh.nix
    ./sandboxed-workspace
  ];

  nix.flakes.enable = true;

  system.stateVersion = "23.11";

  networking.useDHCP = lib.mkDefault true;

  networking.firewall.enable = true;
  networking.firewall.allowPing = true;

  time.timeZone = "America/Denver";
  i18n = {
    defaultLocale = "en_US.UTF-8";
    extraLocaleSettings = {
      LANGUAGE = "en_US.UTF-8";
      LC_ALL = "en_US.UTF-8";
    };
  };

  services.openssh = {
    enable = true;
    # Port 22 is reachable over the tailnet only, through the trusted
    # tailscale0 interface. The initrd unlock sshd has no firewall.
    openFirewall = false;
    # No RSA host key. The ed25519 key stays for clients that cannot verify
    # ML-DSA; known_hosts pins only the ML-DSA key.
    hostKeys = [
      { type = "ed25519"; path = "/etc/ssh/ssh_host_ed25519_key"; }
      { type = "mldsa44-ed25519"; path = "/etc/ssh/ssh_host_mldsa44_ed25519_key"; }
    ];
    settings = {
      PasswordAuthentication = false;
      # Set through extraConfig below: the initrd unlock sshd copies this
      # setting, and it keeps its own list (remote-luks-unlock.nix).
      KexAlgorithms = null;
    };
    # Post-quantum hybrid key exchange only, so a session cannot be recorded
    # now and decrypted once the classical exchange is broken. A client
    # without one of these is refused.
    extraConfig = ''
      KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com
    '';
  };
  programs.mosh.enable = true;

  environment.systemPackages = with pkgs; [
    wget
    kakoune
    htop
    git
    git-lfs
    dnsutils
    tmux
    nethogs
    iotop
    pciutils
    usbutils
    killall
    micro
    helix
    lm_sensors
    picocom
    lf
    gnumake
    tree
  ];

  nixpkgs.config.allowUnfree = true;

  users.mutableUsers = false;
  users.users.googlebot = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "dialout" # serial
    ];
    shell = pkgs.fish;
    openssh.authorizedKeys.keys = config.machines.ssh.userKeys;
    hashedPasswordFile = config.age.secrets.googlebot-hashed-pw.path;
    uid = 1000;
  };
  age.secrets.googlebot-hashed-pw.file = "${config.inputs.secrets}/googlebot-hashed-pw.age";
  users.users.root = {
    openssh.authorizedKeys.keys = config.machines.ssh.deployKeys;
  };
  nix.settings = {
    trusted-users = [ "root" "googlebot" ];
  };

  # don't use sudo
  security.doas.enable = true;
  security.sudo.enable = false;
  security.doas.extraRules = [
    # don't ask for password every time
    { groups = [ "wheel" ]; persist = true; }
  ];

  nix = {
    gc = {
      automatic = !config.boot.isContainer;
      options = "--delete-older-than 14d";
    };
    optimise.automatic = true;
  };

  # agenix decrypts with the machine's post-quantum age identity, never with
  # its ssh host keys: age refuses to mix the two kinds of recipient in a file.
  age.identityPaths = [ "/etc/age/host-identity" ];

  security.acme.acceptTerms = true;
  security.acme.defaults.email = "zuckerberg@neet.dev";

  # Enable Desktop Environment if this is a PC (machine role is "personal")
  de.enable = lib.mkDefault (config.thisMachine.hasRole."personal" && !config.boot.isContainer);
}
