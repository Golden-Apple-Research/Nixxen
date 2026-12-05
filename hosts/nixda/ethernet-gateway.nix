{ ... }:

{
  # eno1 transparent ins Mikrotik-LAN bridgen (br0).
  # nixda selbst bekommt seine Adresse auf br0, NICHT mehr auf eno1 —
  # die LAN-Adresse muss stabil 192.168.88.123 bleiben (k3s/TLS-SANs,
  # Jool pool4, Mikrotik-Routen). br0 trägt deshalb eno1s MAC (unten),
  # dazu passend der statische DHCP-Lease in
  # terraform-local/mikrotik/src/micro1-config.rsc.
  systemd.network.netdevs."10-br0".netdevConfig = {
    Name = "br0";
    Kind = "bridge";

    # Identität pinnen – sonst wandert nixda bei jedem Update.
    # Ohne MACAddress bekommt das Bridge-Netdev eine eigene, aus Machine-ID +
    # Netdev-Namen abgeleitete MAC (gemessen 2026-12-05: 92:22:1a:1a:72:e8).
    # Damit ändern sich zwei Dinge, an denen hartcodierte Adressen hängen:
    #   · DHCP: die Mikrotik-Reservierung gilt für eno1s MAC → .123 fällt weg
    #   · SLAAC-IPv6: EUI-64 aus der br0-MAC → k3s nodeIP, tls-san, jool
    #     (pool4 = 192.168.88.123) und die Mikrotik-Statics passen nicht mehr
    # Ergebnis am 2026-12-05: nixda kam als .115 + …:9022:1aff:fe1a:72e8
    # hoch, k3s lief in einen Restart-Loop (node-ip nicht am Interface) –
    # das sah wie ein Absturz aus. Details:
    # notes/summaries/nixda-update-identitaetswechsel.md
    #
    # Mit eno1s MAC kommen 192.168.88.123 und
    # 2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2 unverändert zurück.
    # Voraussetzung auf dem Mikrotik: DHCP-Reservierung dieser MAC → .123.
    MACAddress = "98:e7:f4:bd:b6:a2";
  };

  systemd.network.networks."10-lan" = {
    matchConfig.Name = "eno1";
    networkConfig.Bridge = "br0";
    linkConfig.RequiredForOnline = "no";
  };

  # USB-Networking für postmarketOS/NixOS-Geräte (Xiaomi per USB-Tethering).
  # VORERST DEAKTIVIERT (2026-12-05): als Ursache für „nach Boot im Netz
  # unreachable“ wird es ausgeschlossen, indem das Interface gar nicht mehr
  # an br0 hängt. Zum Reaktivieren den Block einkommentieren — das Interface
  # erscheint je nach USB-Port z. B. als enp0s20f0u9 oder usb0 und darf
  # hotplug-fähig sein.
  # systemd.network.networks."20-pmos-usb" = {
  #   matchConfig.Name = "en*u* usb*";
  #   networkConfig = {
  #     Bridge = "br0";
  #     ConfigureWithoutCarrier = "yes";
  #     LinkLocalAddressing = "no";
  #   };
  #   linkConfig.RequiredForOnline = "no";
  # };

  systemd.network.networks."30-br0" = {
    matchConfig.Name = "br0";
    networkConfig = {
      DHCP = "yes";

      # Adresse beim Stoppen von networkd NICHT freigeben. Ein switch
      # restartet networkd (bei einem nixpkgs-Bump sogar garantiert, weil
      # systemd neu gebaut wird) – ohne das ist nixda in genau dem Moment
      # offline und holt danach ggf. einen anderen Lease.
      KeepConfiguration = "yes";
    };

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
