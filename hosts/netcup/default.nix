# Produktivsystem fuer den 4-vCPU/8-GiB-netcup-VPS (AMD64, QEMU/KVM, UEFI).
#
# Installation per qcow2-Abbild ueber den netcup-SCP-Image-Import (siehe
# flake.nix, packages.netcup-qcow2 und hosts/netcup/README.md).
#
# Netz-Architektur: kein wg0 mehr — k3s kommuniziert direkt ueber das
# NetBird-Mesh (wt0). Pod- und Service-CIDRs bleiben vorerst unveraendert
# (k3sNode = false, kein Phase-2-CIDR-Cutover).

{
  config,
  modulesPath,
  lib,
  ...
}:
let
  netbird = config.services.nixxen.netbird;
in
{
  imports = [
    ../common
    "${modulesPath}/profiles/qemu-guest.nix"
    ./network.nix
    ../../modules/k3s/agent.nix
    ../../modules/vpn/netbird-node.nix
  ];

  networking.hostName = "netcup";

  services.nixxen.netbird = {
    enable = true;
    # Stabile Adresse des bestehenden Default-Client-State (/var/lib/netbird).
    address = "fd7b:a4f0:71c6:c2f6:c156:1ee2:377b:fa2e";
    # NetBird-IPv6 von nixda (`ip -6 addr show dev wt0` auf nixda).
    controlPlaneAddress = "fd7b:a4f0:71c6:c2f6:fc17:3362:3603:a2a6";
    k3sNode = false;
  };

  warnings =
    lib.optional (netbird.controlPlaneAddress == null)
      "netcup: services.nixxen.netbird.controlPlaneAddress ist nicht gesetzt — k3s serverAddr faellt auf die nicht direkt erreichbare LAN-Adresse aus agent.nix zurueck.";

  services.qemuGuest.enable = true;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Labels wie sie make-disk-image.nix anlegt: ESP (vfat) und nixos (ext4).
  fileSystems = {
    "/" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "ext4";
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

  # k3s-Token per sops-nix (/run/secrets/k3s-token); kein manuelles Ablegen
  # unter /var/lib/secrets/k3s/token mehr noetig. Zusaetzliche Worker koennen
  # spaeter per Option + sops updatekeys umgestellt werden.
  services.nixxen.sopsK3sToken.enable = true;

  # k3s-Agent direkt ueber NetBird (wt0), ohne Umweg ueber das alte wg0-Overlay.
  services.k3s = {
    nodeIP = netbird.address;
    serverAddr = lib.mkIf (
      netbird.controlPlaneAddress != null
    ) "https://[${netbird.controlPlaneAddress}]:6443";
    nodeLabel = [
      "topology.kubernetes.io/zone=wan"
      "homelab.0x84.ch/network=wan"
      "node.0x84.ch/general=true"
    ];
  };

  # Oeffentlich nur SSH (TCP 22) und NetBird P2P (UDP 51830). Kubelet/Cilium
  # laufen ueber wt0, das in netbird-node.nix als trustedInterface gilt.
  networking.firewall.allowedTCPPorts = lib.mkForce [ 22 ];
  networking.firewall.allowedUDPPorts = lib.mkForce [ config.services.netbird.clients.default.port ];
}
