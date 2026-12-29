# Produktivsystem fuer den 4-vCPU/8-GiB-netcup-VPS (AMD64, QEMU/KVM, UEFI).
#
#
# Netz-Architektur: kein wg0 mehr — k3s kommuniziert direkt ueber das
# NetBird-Mesh (wt0). Pod- und Service-CIDRs bleiben vorerst unveraendert
# (k3sNode = false, kein Phase-2-CIDR-Cutover).

{
  config,
  modulesPath,
  lib,
  pkgs,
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

  # Statische Pod-CIDR-/API-Routen ueber wt0: Ciliums autoDirectNodeRoutes kann
  # diese Next-Hops auf netcup nicht selbst installieren (Cilium versucht die
  # LAN-/wg0-Adressen anderer Nodes statt deren NetBird-IPv6 auf wt0). Deren
  # eigene /64-Netzwerke werden von den jeweiligen Peers selbst geroutet.
  networking.interfaces.wt0.ipv6.routes = [
    {
      # rpi4-4g Pod-CIDR (2a02:21b4:8c69:6306::/64), Router = Peer rpi4-4g
      address = "2a02:21b4:8c69:6306::";
      prefixLength = 64;
      via = "fd7b:a4f0:71c6:c2f6:6338:8976:2d1a:ab8c";
    }
    {
      # nixda k8s-API-Host-IP (/128), Router = Peer nixda
      address = "2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2";
      prefixLength = 128;
      via = "fd7b:a4f0:71c6:c2f6:fc17:3362:3603:a2a6";
    }
  ];

  # NetBird laesst Verbindungen zu Host-Sockets (b6a2:6443, k8s-API-Endpoint) auf wt0
  # nur von Peer-NetBird-IPs zu, nicht von Pod-IPs (6307::...). Deshalb maskieren wir
  # ausschliesslich diesen einen Flow auf netcups eigene NetBird-IPv6. Pod-zu-Pod-
  # Verkehr innerhalb 6304::/62 bleibt voellig unangetastet (kein Masquerade).
  systemd.services.k3s-netbird-api-snat = {
    description = "SNAT netcup-Pods -> k8s API auf nixda ueber NetBird-Peer-IP";
    wantedBy = [ "multi-user.target" ];
    after = [ "netbird.service" ];
    path = [ pkgs.nftables ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStop = "${pkgs.nftables}/bin/nft delete table ip6 k3s_netbird_api_snat";
    };
    script = ''
      nft delete table ip6 k3s_netbird_api_snat 2>/dev/null || true
      nft add table ip6 k3s_netbird_api_snat
      nft 'add chain ip6 k3s_netbird_api_snat post { type nat hook postrouting priority srcnat; policy accept; }'
      nft add rule ip6 k3s_netbird_api_snat post ip6 saddr 2a02:21b4:8c69:6307::/64 ip6 daddr 2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2 tcp dport 6443 snat to fd7b:a4f0:71c6:c2f6:c156:1ee2:377b:fa2e
    '';
  };
}
