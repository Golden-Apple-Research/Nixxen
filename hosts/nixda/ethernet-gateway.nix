{ ... }:

{
  # eno1 und USB-Ethernet transparent ins Mikrotik-LAN bridgen.
  # nixda selbst bekommt seine Adresse auf br0, NICHT mehr auf eno1.
  # Vor dem Switch: DHCP-Reservierung für nixda auf dem Mikrotik prüfen —
  # br0 kann eine andere MAC als eno1 bekommen. Die LAN-Adresse muss stabil
  # 192.168.88.123 bleiben (k3s/TLS-SANs, Jool pool4, Mikrotik-Routen).
  systemd.network.netdevs."10-br0".netdevConfig = {
    Name = "br0";
    Kind = "bridge";
  };

  systemd.network.networks."10-lan" = {
    matchConfig.Name = "eno1";
    networkConfig.Bridge = "br0";
    linkConfig.RequiredForOnline = "no";
  };

  # USB-Networking für postmarketOS/NixOS-Geräte. Das Interface erscheint je
  # nach USB-Port z. B. als enp0s20f0u9 oder usb0 und darf hotplug-fähig sein.
  systemd.network.networks."20-pmos-usb" = {
    matchConfig.Name = "en*u* usb*";
    networkConfig = {
      Bridge = "br0";
      ConfigureWithoutCarrier = "yes";
      LinkLocalAddressing = "no";
    };
    linkConfig.RequiredForOnline = "no";
  };

  systemd.network.networks."30-br0" = {
    matchConfig.Name = "br0";
    networkConfig.DHCP = "yes";

    # Übergang: Xiaomi ist bis zur NetworkManager-Umstellung unter
    # 172.16.42.1 erreichbar. Entfernen, sobald es seinen .88-Lease nutzt.
    address = [ "172.16.42.2/24" ];

    linkConfig.RequiredForOnline = "routable";
  };

  # Das bisherige NAT 172.16.42.0/24 -> eno1 entfällt komplett. Gebridgter
  # Verkehr soll außerdem nicht durch nixdas Host-Firewall laufen: die
  # Mikrotik-LAN-Hosts und das Xiaomi sollen transparent miteinander reden.
  boot.kernel.sysctl = {
    "net.bridge.bridge-nf-call-iptables" = 0;
    "net.bridge.bridge-nf-call-ip6tables" = 0;
  };
}
