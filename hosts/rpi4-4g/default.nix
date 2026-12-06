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

  # Node-IP = die EUI-64-SLAAC-Adresse von end0 (onboard-MAC
  # dc:a6:32:2e:39:01 -> dea6:32ff:fe2e:3901, U/L-Bit geflippt).
  #
  # Vorher stand hier 2a02:21b4:8c69:6300:f84d:6dab:83fd:74c2 — eine
  # Stable-Privacy-Adresse (RFC 7217), die der Pi nach einem Netz-Setup-
  # Wechsel nicht mehr generiert. Folge (2026-12-06 gefunden): die
  # Adresse existierte auf dem Host NICHT mehr, alle Pakete dorthin
  # liefen per NDP ins Leere. Symptome:
  #   - Pod -> eigenes Kubelet (:10250) Timeout -> juicefs-csi-node
  #     CrashLoop (Start brauchte >55 s bis zum gRPC-Bind)
  #   - Prometheus kubelet-Targets fuer rpi4-4g down
  #   - Cilium autoDirectNodeRoutes: 6306::/64 via <tote IP> -> alle
  #     Pods auf rpi4-4g fuer den Rest des Clusters unerreichbar
  #     (nur rpi -> andere Nodes funktionierte)
  # Das Kubelet laeuft weiter (bindet *:10250) und der Apiserver erreicht
  # es ueber den Hostnamen -> IPv4, deshalb blieb der Node "Ready".
  #
  # Abhaengigkeiten dieser Adresse: WAN-Praefix des ISP (/56) UND MAC von
  # end0 bleiben stabil — beides ist hier gegeben (kein MAC-Randomizing).
  # Wer es hart will, pinnt die Adresse zusaetzlich statisch:
  #   networking.interfaces.end0.ipv6.addresses = [
  #     { address = "2a02:21b4:8c69:6300:dea6:32ff:fe2e:3901"; prefixLength = 64; }
  #   ];
  services.k3s.nodeIP = "2a02:21b4:8c69:6300:dea6:32ff:fe2e:3901";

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
