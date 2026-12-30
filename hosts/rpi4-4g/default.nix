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
  services.nixxen.netbird.address = "fd7b:a4f0:71c6:c2f6:6338:8976:2d1a:ab8c";
  # services.nixxen.netbird.k3sNode = true; # NICHT aktivieren (wuerde Pod/Service-CIDRs aendern)

  # NetBird-IPv6 als Node-IP (VXLAN-Aussen-IP), Pod-CIDR bleibt unveraendert.
  services.k3s.nodeIP = "fd7b:a4f0:71c6:c2f6:6338:8976:2d1a:ab8c";

  image.baseName = "nixos-rpi4-4g";

  hardware.enableRedistributableFirmware = lib.mkForce false;
  boot.supportedFilesystems.zfs = lib.mkForce false;

  users.users.root.openssh.authorizedKeys.keys = [
    "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIE0eEEBd//xMxb9O3662lYYnKN2o8Q4BJh0NSbMVoSfIAAAACHNzaDpyb290 root@tsathoggua"
  ];

}
