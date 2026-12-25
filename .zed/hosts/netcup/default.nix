# Produktivsystem fuer den 4-vCPU/8-GiB-netcup-VPS (AMD64, QEMU/KVM, UEFI).
#
# Installation: kein Installer, sondern ein fertiges qcow2-Abbild, das in der
# netcup-SCP unter "Images -> Custom image upload" hochgeladen und auf die
# Platte der VM importiert wird (siehe flake.nix, packages.netcup-qcow2 und
# hosts/netcup/README.md). Das partitionierte Abbild (GPT: ESP + ext4-Root)
# liefert make-disk-image.nix; die Root-Partition wächst beim ersten Boot auf
# die volle Platte.
#
# Die Diagnose-ISO (diagnostics.nix) importiert diese Datei bewusst NICHT.
{ modulesPath, lib, ... }:
{
  imports = [
    ../common
    "${modulesPath}/profiles/qemu-guest.nix"
    ./network.nix
    ../../modules/k3s/agent.nix
    ../../modules/vpn/netbird-node.nix
    ../../modules/vpn/wireguard.nix
  ];

  networking.hostName = "netcup";

  # Phase 1: Mesh-Onboarding, bisherige k3s-Adressen/CIDRs bleiben aktiv.
  services.nixxen.netbird.enable = true;
  # Stabile Adresse des bestehenden Default-Client-State (/var/lib/netbird).
  services.nixxen.netbird.address = "fd7b:a4f0:71c6:c2f6:c156:1ee2:377b:fa2e";
  # services.nixxen.netbird.controlPlaneAddress = "…";  # NetBird-IPv6 von nixda
  # services.nixxen.netbird.k3sNode = true; # erst fuer den Phase-2-Cutover
  services.qemuGuest.enable = true;

  # Firmware: netcup stellt Neuinstallationen auf UEFI-Boot um (OVMF), das
  # laesst sich in den Servereinstellungen der SCP ein-/abschalten. Hier
  # systemd-boot statt GRUB: make-disk-image.nix kann den Bootloader direkt
  # beim Image-Bau in die ESP schreiben, ohne dass die VM je gebootet hat.
  # Voraussetzung fuer den Import ist also der Boot-Modus UEFI in der SCP.
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Labels wie sie make-disk-image.nix anlegt: ESP (vfat) und nixos (ext4).
  # Kein Disko, kein automatisches Formatieren auf der laufenden VM.
  fileSystems = {
    "/" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "ext4";
      # Das Image ist nur so gross wie sein Inhalt (plus Puffer); die
      # 160-GiB-Platte der VM erschliesst growpart + systemd-growfs beim
      # ersten Boot.
      autoResize = true;
    };
    "/boot" = {
      device = "/dev/disk/by-label/ESP";
      fsType = "vfat";
      options = [
        "fmask=0077"
        "dmask=0077"
      ];
    };
  };
  boot.growPartition = true;

  users.users.root.openssh.authorizedKeys.keys = [
    "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIE0eEEBd//xMxb9O3662lYYnKN2o8Q4BJh0NSbMVoSfIAAAACHNzaDpyb290 root@tsathoggua"
  ];
  # --- WireGuard-Overlay: analog RackNerd ---------------------------------
  # Der direkte Pfad Heimnetz <-> netcup ist auf IP-Ebene unterbrochen.
  # NetBird liefert den Transport: Der Host laeuft mit dem normalen NetBird-
  # Daemon (einmalig manuell per 'netbird up --setup-key ...' onboardet;
  # der Client installiert dabei seinen eigenen systemd-Service). Der
  # netbird-operator im Cluster managt Routing/Agent Network ueber eigene
  # Pod-Clients -- der Node-Daemon ist nur fuer wg0 zustaendig.
  # nixda setzt als Endpoint die NetBird-Adresse dieses Hosts. Dieser Host
  # wartet auf Port 51820 (ueber nb-k3s) und setzt keinen eigenen endpoint.
  # Public Key nach dem ersten Boot auslesen:
  #   sudo cat /etc/wireguard/wg0.key | wg pubkey
  services.nixxen.wireguard = {
    enable = true;
    role = "client";
    # fd42:7::1 = nixda (Hub), fd42:7::4 = racknerd
    address = "fd42:7::5/64";
    endpoint = null;
    # NetBird-Tunnel hat MTU 1280; wg0 braucht darin 60 Bytes Kopf.
    mtu = 1220;
    serverPublicKey = "1WNZ3ny64CRPKEoXmoxM9Y2M7d83KzeCPf9HkrHMAyw=";
    # Nur die Cluster- und Heimatnetze gehen durch den Tunnel; alles andere
    # (z. B. cache.nixos.org) verlaesst den Host direkt ueber ens3. Das
    # Heimat-/56 enthaelt Pod- (6304::/62), Service- (6308::/112),
    # LoadBalancer-CIDR (6309::/112) und NAT64-Präfix (63ff::/96), ueber das
    # IPv4-only-Registries aus den Pods erreichbar sind.
    allowedIPs = [
      "fd42:7::/64"
      "2a02:21b4:8c69:6300::/56"
    ];
  };

  # --- k3s-Agent: Control Plane ausschliesslich ueber wg0 -----------------
  services.k3s = {
    serverAddr = "https://[fd42:7::1]:6443";
    nodeIP = "fd42:7::5";
    nodeLabel = [
      "topology.kubernetes.io/zone=wan"
      "homelab.0x84.ch/network=wan"
      "node.0x84.ch/general=true"
    ];
  };

  # Oeffentlich nur SSH. Kubelet/Cilium-Ports sind nur ueber den Tunnel
  # erreichbar (agent.nix oeffnet zusaetzlich UDP 51820 fuer WireGuard).
  networking.firewall.allowedTCPPorts = lib.mkForce [ 22 ];
  networking.firewall.interfaces.wg0.allowedTCPPorts = [
    10250 # Kubelet
    4240 # Cilium health
    4244 # Hubble Peer
  ];
}
