# RackNerd VPS: externer k3s-Worker über route64 und einen direkten
# WireGuard-Hub auf nixda. Der bisherige Mikrotik-Tunnel bleibt bestehen,
# weil die IPv6-Default-Route des Heimnetzes durch ihn läuft.
{ lib, ... }:

{
  imports = [
    ../common
    ./hardware-configuration.nix
    ../../modules/k3s/agent.nix
    ../../modules/vpn/wireguard.nix
  ];

  networking.hostName = "racknerd";

  # Kleine VPS: kalte Speicherseiten zuerst komprimiert im RAM auslagern.
  # Die vorhandene 1,2-GiB-Swappartition auf vda3 bleibt als Fallback aktiv.
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
    priority = 100;
  };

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

  # Zusätzlich zum Hardware-Key des Notebooks darf dieser Host-spezifische
  # Key den ersten bzw. späteren Recovery-Zugang verwenden.
  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFILlnKJL3G5oR+t8UT+A/g938qe7CiJlDDNa9wQ38gJ root@racknerd-3297d23"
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
    ];
  };

  services.k3s = {
    # API ausschließlich über das direkte Overlay.
    serverAddr = lib.mkForce "https://[fd42:7::1]:6443";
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
    extraFlags = lib.mkForce ''
      --node-ip=fd42:7::4 \
      --kubelet-arg=node-ip=fd42:7::4
    '';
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
