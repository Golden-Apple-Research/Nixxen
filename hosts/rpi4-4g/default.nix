# k3s-Worker: Raspberry Pi 4, 4 GB RAM
{
  # config,
  lib,
  # pkgs,
  # nixos-hardware,
  nixpkgs,
  ...
}:

{
  imports = [
    ../common
    ../../modules/hardware/rpi4.nix
    ../../modules/k3s/agent.nix
    ../../modules/vpn/netbird-node.nix
    ../../modules/vpn/wireguard.nix

    (nixpkgs + "/nixos/modules/installer/sd-card/sd-image-aarch64.nix")
  ];

  networking.hostName = "rpi4-4g";

  # Phase 1: Mesh-Onboarding, bisherige k3s-Adressen/CIDRs bleiben aktiv.
  services.nixxen.netbird.enable = true;
  # services.nixxen.netbird.address = "…";  # nach dem Peer-Join aus dem Panel
  # services.nixxen.netbird.controlPlaneAddress = "…";  # NetBird-IPv6 von nixda
  # services.nixxen.netbird.k3sNode = true; # erst fuer den Phase-2-Cutover

  services.k3s.nodeIP = "2a02:21b4:8c69:6300:dea6:32ff:fe2e:3901";

  image.baseName = "nixos-rpi4-4g";

  hardware.enableRedistributableFirmware = lib.mkForce false;
  boot.supportedFilesystems.zfs = lib.mkForce false;

  users.users.root.openssh.authorizedKeys.keys = [
    "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIE0eEEBd//xMxb9O3662lYYnKN2o8Q4BJh0NSbMVoSfIAAAACHNzaDpyb290 root@tsathoggua"
  ];

}
