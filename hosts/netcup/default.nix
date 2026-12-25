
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

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;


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

  users.users.root.openssh.authorizedKeys.keys = [
    "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIE0eEEBd//xMxb9O3662lYYnKN2o8Q4BJh0NSbMVoSfIAAAACHNzaDpyb290 root@tsathoggua"
  ];

  services.nixxen.wireguard = {
    enable = true;
    role = "client";
    # fd42:7::1 = nixda (Hub), fd42:7::4 = racknerd
    address = "fd42:7::5/64";
    endpoint = null;
    # NetBird-Tunnel hat MTU 1280; wg0 braucht darin 60 Bytes Kopf.
    mtu = 1220;
    serverPublicKey = "1WNZ3ny64CRPKEoXmoxM9Y2M7d83KzeCPf9HkrHMAyw=";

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

  networking.firewall.allowedTCPPorts = lib.mkForce [ 22 ];
  networking.firewall.interfaces.wg0.allowedTCPPorts = [
    10250 # Kubelet
    4240 # Cilium health
    4244 # Hubble Peer
  ];
}
