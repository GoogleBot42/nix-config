{ lib, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./tv-stream.nix
  ];

  # don't use remote builders
  nix.distributedBuilds = lib.mkForce false;
}
