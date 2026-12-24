{ ... }:

{
  imports = [
    ./firmware.nix
    ./efi.nix
    ./bios.nix
    ./remote-luks-unlock.nix
    ./initrd-tailscale.nix
  ];
}
