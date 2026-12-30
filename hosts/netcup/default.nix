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

  # WICHTIG: Kein networking.interfaces.wt0 auf diesem Host! Bei useNetworkd = true
  # erzeugt NixOS daraus eine 40-wt0.network-Datei, mit der systemd-networkd wt0
  # uebernimmt und beim Reload NetBirds eigene Adressen/Routing-Regeln/Tabellen
  # wegflusht (Beobachtung 2026-12-29: NetBird-IPs und Tabelle 7120 weg, node-exporter
  # Probe-Timeouts). Statische Routen daher direkt per `ip route replace` setzen:
  # - rpi4-4g Pod-CIDR 6306::/64 via rpi4 NetBird-IP (Cilium legt diese Direkt-Route auf
  #   netcup nicht selbst an)
  # - nixda k8s-API-Host-IP b6a2/128 via nixda NetBird-IP
  systemd.services.k3s-netbird-wt0-routes = {
    description = "Statische k3s-Pod-/API-Routen ueber NetBird wt0";
    wantedBy = [ "multi-user.target" ];
    after = [ "netbird.service" ];
    path = [ pkgs.iproute2 ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      ip -6 route replace 2a02:21b4:8c69:6306::/64 via fd7b:a4f0:71c6:c2f6:6338:8976:2d1a:ab8c dev wt0 onlink
      ip -6 route replace 2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2/128 via fd7b:a4f0:71c6:c2f6:fc17:3362:3603:a2a6 dev wt0 onlink
    '';
  };

  # NetBird auf wt0 laesst Pakete nur mit Peer-NetBird-IP als Quelle zu, nicht mit
  # Pod-IPs (6307::...). Deshalb alle Pod-Pakete, die netcup ueber wt0 verlassen, auf
  # netcups NetBird-IPv6 maskieren (umfasst auch den bisherigen Einzelfall API :6443).
  # Rueckverkehr geht zur NetBird-IP und wird per Conntrack wieder auf die Pod-IP
  # uebersetzt. Ziel-CiliumNetworkPolicies muessen diese Quell-IP erlauben
  # (im k3s-Repo via fromEntities remote-node im Namespace juicefs, weil Cilium
  # die NetBird-IP des Remote-Nodes als remote-node-Identitaet einstuft).
  systemd.services.k3s-netbird-pod-snat = {
    description = "SNAT netcup-Pods -> Cluster ueber NetBird-Peer-IP (wt0)";
    wantedBy = [ "multi-user.target" ];
    after = [ "netbird.service" ];
    path = [ pkgs.nftables ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStop = "${pkgs.nftables}/bin/nft delete table ip6 k3s_netbird_pod_snat";
    };
    script = ''
      # Alte Einzelflow-Tabelle (nur API :6443) beim Wechsel entfernen
      nft delete table ip6 k3s_netbird_api_snat 2>/dev/null || true
      nft delete table ip6 k3s_netbird_pod_snat 2>/dev/null || true
      nft add table ip6 k3s_netbird_pod_snat
      nft 'add chain ip6 k3s_netbird_pod_snat post { type nat hook postrouting priority srcnat; policy accept; }'
      nft add rule ip6 k3s_netbird_pod_snat post oifname "wt0" ip6 saddr 2a02:21b4:8c69:6307::/64 snat to ${netbird.address}
    '';
  };
}
