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
    ../../modules/vpn/wireguard.nix

    # Fertiges SD-/USB-Image bauen (siehe README): bringt RPi-Firmware,
    # u-boot und extlinux mit — der Pi bootet damit komplett von /dev/sda.
    (nixpkgs + "/nixos/modules/installer/sd-card/sd-image-aarch64.nix")
  ];

  networking.hostName = "rpi4-4g";

  # Eigenes /128 aus dem LAN-Präfix als Node-IP (Single-Stack IPv6: sonst
  # nimmt das kubelet IPv4 als primäre Familie). Landet als --node-ip in k3s
  # und von dort im kubelet.
  services.k3s.nodeIP = "2a02:21b4:8c69:6300:f84d:6dab:83fd:74c2";

  # Wurzel liegt auf dem USB-Stick (ext4, Label NIXOS_SD — siehe
  # modules/hardware/rpi4.nix). Die Wurzel-Partition wächst beim ersten
  # Boot auf die volle Stick-Größe (sdImage.expandOnBoot).
  image.baseName = "nixos-rpi4-4g";

  # Headless k3s-Node am Ethernet-Kabel: keine WLAN/BT-Firmware, kein ZFS.
  # Beides sind Derivations mit `allowSubstitutes = false`, die auf x86_64
  # sonst unter qemu gebaut werden müssten (Firmware-Kompression / zfs-
  # Kernelmodule = Stunden).
  hardware.enableRedistributableFirmware = lib.mkForce false;
  boot.supportedFilesystems.zfs = lib.mkForce false;


  users.users.root.openssh.authorizedKeys.keys = [
    "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIE0eEEBd//xMxb9O3662lYYnKN2o8Q4BJh0NSbMVoSfIAAAACHNzaDpyb290 root@tsathoggua"
  ];

  # Overlay-Verbindung zu nixda (Hub) – PubKey von nixda eintragen
  # services.nixxen.wireguard = {
  #   enable = true;
  #   role = "client";
  #   address = "10.42.7.2/24";
  #   serverPublicKey = "…";
  # };
}
