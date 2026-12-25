# k3s-Worker: Raspberry Pi 4, 8 GB RAM
{
  config,
  lib,
  pkgs,
  nixos-hardware,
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

    # SD-Karten-Image bauen (siehe README) – dafür diesen Import aktivieren:
    # (nixpkgs + "/nixos/modules/installer/sd-card/sd-image-aarch64.nix")
  ];

  networking.hostName = "rpi4-8g";

  # Phase 1: Mesh-Onboarding, bisherige k3s-Adressen/CIDRs bleiben aktiv.
  services.nixxen.netbird.enable = true;
  # services.nixxen.netbird.address = "…";  # nach dem Peer-Join aus dem Panel
  # services.nixxen.netbird.controlPlaneAddress = "…";  # NetBird-IPv6 von nixda
  # services.nixxen.netbird.k3sNode = true; # erst fuer den Phase-2-Cutover

  # Overlay-Verbindung zu nixda (Hub) – PubKey von nixda eintragen
  # services.nixxen.wireguard = {
  #   enable = true;
  #   role = "client";
  #   address = "10.42.7.3/24";
  #   serverPublicKey = "…";
  # };
}
