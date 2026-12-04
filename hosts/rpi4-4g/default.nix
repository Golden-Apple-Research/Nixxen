# k3s-Worker: Raspberry Pi 4, 4 GB RAM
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
    ../../modules/vpn/wireguard.nix

    # Fertiges SD-/USB-Image bauen (siehe README): bringt RPi-Firmware,
    # u-boot und extlinux mit — der Pi bootet damit komplett von /dev/sda.
    (nixpkgs + "/nixos/modules/installer/sd-card/sd-image-aarch64.nix")
  ];

  networking.hostName = "rpi4-4g";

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

  # Notfall-/Installations-Zugang mit normalem Ed25519-Key. Der
  # sk-ssh-Key aus hosts/common braucht das FIDO-Stöckchen, das am
  # headless Pi-Deploy nicht verfügbar ist.
  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFILlnKJL3G5oR+t8UT+A/g938qe7CiJlDDNa9wQ38gJ root@racknerd-3297d23"
  ];

  # Overlay-Verbindung zu nixda (Hub) – PubKey von nixda eintragen
  # services.nixxen.wireguard = {
  #   enable = true;
  #   role = "client";
  #   address = "10.42.7.2/24";
  #   serverPublicKey = "…";
  # };
}
