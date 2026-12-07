# RackNerd VPS: externer k3s-Worker über route64 und einen direkten
# WireGuard-Hub auf nixda. Der bisherige Mikrotik-Tunnel bleibt bestehen,
# weil die IPv6-Default-Route des Heimnetzes durch ihn läuft.
{ lib, pkgs, ... }:

{
  imports = [
    ../common
    ./hardware-configuration.nix
    ../../modules/k3s/agent.nix
    ../../modules/vpn/wireguard.nix
  ];

  networking.hostName = "racknerd";

  # Kein zram (2026-12-07 entfernt). Verdacht: zram (50% von ~2,2 GiB, zstd)
  # plus die 1,2-GiB-Swappartition auf vda3 ergeben eine Reclaim-Schleife —
  # sobald der komprimierte Speicher voll lief, pendelten Seiten zwischen zram
  # und Disk-Swap. Auffaellig war dauerhaft hohe CPU-Last aus alloy (Logs
  # schreiben/tailen) ohne Ruhephase. Erst ohne zram beobachten; kommt die Last
  # zurueck, liegt es an alloy selbst (Promtail-Positionen, viele Pod-Logs).
  # Die vda3-Swappartition (hosts/racknerd/hardware-configuration.nix) bleibt
  # als Fallback aktiv.

  networking.useNetworkd = true;
  networking.useDHCP = false;

  networking.interfaces.ens3.ipv4.addresses = [
    {
      address = "23.94.101.184";
      prefixLength = 24;
    }
  ];
  networking.defaultGateway = {
    address = "23.94.101.1";
    interface = "ens3";
  };
  networking.nameservers = [
    "1.1.1.1"
    "8.8.8.8"
  ];

  # Permanenter Rescue-Zugang über das BIOS-GRUB-Menü. Die VPS hat kein
  # DHCP; deshalb konfiguriert iPXE den Provider-Uplink selbst statisch.
  boot.loader.grub.ipxe."netboot-xyz" = ''
    #!ipxe
    ifopen net0
    set net0/ip 23.94.101.184
    set net0/netmask 255.255.255.0
    set net0/gateway 23.94.101.1
    set dns 1.1.1.1
    chain --autofree https://boot.netboot.xyz
  '';

  users.users.root.openssh.authorizedKeys.keys = [
    "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIE0eEEBd//xMxb9O3662lYYnKN2o8Q4BJh0NSbMVoSfIAAAACHNzaDpyb290 root@tsathoggua"
  ];

  # Die Private Keys liegen als reine Schlüsseldateien unter /etc/wireguard
  # und werden bewusst nicht in Git/Nix-Store kopiert.
  networking.wireguard.interfaces = {
    route64 = {
      ips = [ "2a11:6c7:f04:2ac::2/64" ];
      privateKeyFile = "/etc/wireguard/route64.key";
      peers = [
        {
          publicKey = "Ev69yelo7o5JrY376N9Ltd14+BR07Tb1wdePFgDOP3A=";
          allowedIPs = [
            "::/1"
            "8000::/1"
          ];
          endpoint = "118.91.187.67:20130";
          persistentKeepalive = 15;
        }
      ];
    };

    mikrotik = {
      ips = [ "2a11:6c7:1202:ac01::1/64" ];
      listenPort = 51821;
      privateKeyFile = "/etc/wireguard/mikrotik.key";
      peers = [
        {
          publicKey = "7wNMCkzJ+yi0Aho96MCfkRqwnSU1euX+lRpxsTlvHlk=";
          allowedIPs = [
            "2a11:6c7:1202:ac01::2/128"
            "2a11:6c7:1202:ac00::/56"
          ];
          persistentKeepalive = 30;
        }
      ];
    };
  };

  # Direktes IPv6-Overlay zu nixda. nixda initiiert den Tunnel über den
  # festen IPv4-Underlay der VPS; deshalb braucht RackNerd keinen eigenen
  # Endpoint und keine /128-Ausnahmeroute für den Cluster-Verkehr.
  services.nixxen.wireguard = {
    enable = true;
    role = "client";
    address = "fd42:7::4/64";
    endpoint = null;
    serverPublicKey = "1WNZ3ny64CRPKEoXmoxM9Y2M7d83KzeCPf9HkrHMAyw=";
    allowedIPs = [
      "fd42:7::/64"
      "2a02:21b4:8c69:6300::/56"
      # Internet-Ziele der Pods laufen ebenfalls durch den Tunnel: nur nixda
      # announced das /56 beim Provider, mit einer Pod-Adresse (2a02:21b4:
      # 8c69:6305::/64) käme direkt beim Provider keine Antwort zurück.
      # ::/0 ist nicht die Host-Route, sondern die Cryptokey-Freigabe — ohne
      # sie verwirft WireGuard die Pakete, die per Policy-Rule in wg0 zeigen.
      # Der Host selbst bleibt auf route64, weil dort ::/1 und 8000::/1 als
      # spezifischere Routen liegen.
      "::/0"
    ];
  };

  # Pod-IPv6 (Cilium, nixdas /56) für Internet-Ziele über den wg0-Tunnel zu
  # nixda schicken; Cluster-interne Ziele weiter über die main-Tabelle, damit
  # Pod↔Pod und Pod→Node nicht durch den Tunnel laufen.
  # nixda routet das /56 nativ (kein NAT66) und hat die Rückroute für das
  # Pod-CIDR von RackNerd in seiner Peer-Konfiguration.
  systemd.services.racknerd-pod-egress = {
    description = "Policy-Routing: Pod-IPv6-Egress über wg0 zu nixda";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-networkd.service" ];
    partOf = [ "systemd-networkd.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      ${pkgs.iproute2}/bin/ip -6 rule add pref 100 from 2a02:21b4:8c69:6300::/56 to 2a02:21b4:8c69:6300::/56 lookup main 2>/dev/null || true
      ${pkgs.iproute2}/bin/ip -6 rule add pref 200 from 2a02:21b4:8c69:6300::/56 lookup 100 2>/dev/null || true
      ${pkgs.iproute2}/bin/ip -6 route replace default dev wg0 table 100
    '';
  };

  services.k3s = {
    # API ausschließlich über das direkte Overlay.
    serverAddr = lib.mkForce "https://[fd42:7::1]:6443";
    # node-ip aus dem Overlay. k3s reicht die Node-IP selbst an das kubelet
    # weiter (pkg/daemons/agent/agent_linux.go), ein zusätzliches
    # --kubelet-arg=node-ip=… ist redundant und ist rausgeflogen.
    nodeIP = lib.mkForce "fd42:7::4";
    nodeLabel = lib.mkForce [
      "topology.kubernetes.io/zone=wan"
      "homelab.0x84.ch/network=wan"
    ];
    extraKubeletConfig = {
      # RAM für NixOS, SSH, WireGuard und k3s beim Scheduling abziehen.
      # 256Mi/250Mi kosteten 506Mi von 2471Mi Capacity -> allocatable nur
      # 1965Mi, wodurch omnigent + JuiceFS-Mount-Pod nicht mehr passten.
      # Der Host hat 2,4G Swap: lieber sporadisch swappen als Requests
      # verweigern. Allocatable jetzt 2215Mi.
      systemReserved.memory = "128Mi";
      # Pods kontrolliert evicten, bevor der systemweite OOM-Killer eingreift.
      evictionHard."memory.available" = "100Mi";
    };
  };

  # Der allgemeine Agent öffnet diese Ports global. Auf der öffentlich
  # erreichbaren VPS werden sie stattdessen nur auf den beiden Heimnetz-
  # Tunneln akzeptiert; nixda erreicht die Node-IP über das direkte Overlay.
  networking.firewall.allowedTCPPorts = lib.mkForce [ 22 ];
  networking.firewall.interfaces = {
    wg0.allowedTCPPorts = [
      10250
      4240
      4244
    ];
    mikrotik.allowedTCPPorts = [
      10250
      4240
      4244
    ];
    # JuiceFS CSI pollt aus seinem Pod das eigene Kubelet. Solche Pakete
    # kommen über das lokale Cilium-veth herein, nicht über wg0.
    "lxc+".allowedTCPPorts = [
      10250
      4240
    ];
  };
}
