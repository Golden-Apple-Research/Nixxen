# Main Server nixda
# Headless, Intel 4 Core / 32 GB RAM – Build-Server, k3s-Server, Spielwiese
{
  config,
  lib,
  pkgs,
  ...
}:

{
  imports = [
    ../common
    ./hardware-configuration.nix
    ./ethernet-gateway.nix
    ../../modules/k3s/server.nix
    ../../modules/vpn/wireguard.nix
    ../../modules/vpn/netbird-k3s.nix
    # NAT64/DNS64: der Cluster ist Single-Stack IPv6, IPv4-only-Ziele
    # (ghcr.io, github.com, Supabase-Pooler) brauchen Übersetzung.
    ../../modules/networking/nat64-dns64.nix
  ];

  networking.hostName = "nixda";

  # Der kube-apiserver (OIDC-Flags in modules/k3s/server.nix) muss die Issuer-
  # URL https://auth.intra.0x84.ch für Discovery+JWKS auflösen. Split-by-Design
  # löst intra.0x84.ch nur im NetBird-DNS auf (Workstations, wt0) — nixda
  # fragt den Mikrotik und erhält NXDOMAIN. Stattdessen zeigt der Eintrag auf
  # die LoadBalancer-IP des cluster-gateway (Cilium LB-IPAM, k3s/gateway/),
  # exakt der Wert, den NetBird-DNS liefert; die /112 routet der Mikrotik auf
  # nixda. TLS passt: Wildcard-Zertifikat *.intra.0x84.ch (Let's Encrypt,
  # System-CA).
  networking.extraHosts = ''
    2a02:21b4:8c69:6309::1 auth.intra.0x84.ch
  '';

  # Bootloader – stand vorher in der alten configuration.nix
  # (nixos-generate-config legt die nicht in die hardware-configuration.nix)
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # ethernet-gateway.nix nutzt systemd-networkd (.network-Dateien greifen
  # nur mit aktiviertem networkd). Achtung bei Remote-Wechsel:
  # erst prüfen, dass DHCP auf eno1 über networkd weiter funktioniert!
  networking.useNetworkd = true;

  # hardware-configuration.nix setzt networking.useDHCP = mkDefault true.
  # Das erzeugt 99-ethernet-default-dhcp.network mit `Match: Type=ether` –
  # das matcht auch eno1, den Bridge-Port von br0. eno1 holte sich dadurch
  # einen zweiten Lease (zweite IPv4 + zweite Default-Route, verwirrt
  # rpfilter/Ping). DHCP gehört ausschließlich auf br0 (30-br0.network).
  networking.useDHCP = lib.mkForce false;

  # --- Update-Robustheit: nicht die halbe Welt im switch restarten -------
  # Ein nixpkgs-Bump baut systemd neu → JEDE Unit-Datei ändert sich → der
  # switch restartet sonst networkd, sshd, k3s, jool, unbound, … mitten im
  # Betrieb. Auf einem Router + Control-Plane-Node reißt das das Netz weg
  # und hinterlässt einen halb aktivierten Zustand (genau das passiert am
  # 2026-12-05). Diese Units starten deshalb nicht mehr per Aktivierung neu;
  # Änderungen greifen beim nächsten Reboot oder bewusst per
  # `systemctl restart <unit>`.
  #
  # Folge für k3s: geänderte extraFlags/nodeIP aus modules/k3s/server.nix
  # brauchen ab jetzt ein manuelles `systemctl restart k3s`.
  #
  # Empfehlung für nixda: `nixos-rebuild boot` + Reboot statt `switch`.
  #
  # NICHT gepinnt: sshd. NixOS startet sshd beim switch absichtlich neu, denn
  # sshd liest /etc/pam.d/sshd pro Verbindung neu ein. Läuft nach einem
  # nixpkgs-Bump noch der alte Prozess, lädt er die neuen PAM-Module gegen
  # seine alte glibc → "GLIBC_2.43 not found" → jede neue Anmeldung scheitert
  # mit "Connection closed" (gesehen 2026-12-05). Bestehende Sessions
  # überleben der Neustart, er ist also unproblematisch.
  systemd.services.systemd-networkd.restartIfChanged = false;
  systemd.services.jool-nat64-default.restartIfChanged = false;
  systemd.services.k3s.restartIfChanged = false;

  # NetBird-Underlay für den Hub: netcup (und später ggf. weitere Remote-
  # Nodes) erreichen wg0 nur über den NetBird-Tunnel. Der Setup-Key (sops)
  # muss unter /var/lib/secrets/netbird/setup-key liegen.
  services.nixxen.netbird.enable = true;

  # WireGuard-Hub für den k3s-Cluster (Client-Peers unten eintragen)
  services.nixxen.wireguard = {
    enable = true;
    role = "server";
    address = "10.142.7.1/24";
    extraAddresses = [ "fd42:7::1/64" ];
    # Die Remote-Nodes (racknerd, netcup) erreichen wg0 durch den NetBird-
    # Tunnel (MTU 1280); innerhalb bleibt Platz für den WireGuard-Kopf.
    mtu = 1220;
    peers = [
      # { publicKey = "…"; allowedIPs = [ "10.42.7.2/32" ]; }  # rpi4-4g
      # { publicKey = "…"; allowedIPs = [ "10.42.7.3/32" ]; }  # rpi4-8g
      {
        publicKey = "RPuqsBfb5XWIWlNZhIW88+oB/u0Jdn5a1X95XgcnA38=";
        allowedIPs = [ "10.142.7.2/32" ];
      }
      {
        # RackNerd: Overlay-Adresse plus dessen Cilium-Pod-CIDR. Letzteres
        # sorgt zugleich für die Rückroute aus den bestehenden Nodes/Pods.
        publicKey = "+9jh9/QR1MbjDPV4uK33wRfMgxI/1toN/506HZmXAF4=";
        # Heim-IPv6-Firewall lässt kein neues eingehendes UDP zu. Deshalb
        # initiiert nixda diesen direkten Tunnel nach außen. Der feste IPv4-
        # Underlay vermeidet zusätzliches WG-in-route64 und dessen MTU-Verlust;
        # das Cluster-Overlay innerhalb von wg0 bleibt IPv6.
        endpoint = "23.94.101.184:51820";
        persistentKeepalive = 25;
        allowedIPs = [
          "fd42:7::4/128"
          "2a02:21b4:8c69:6305::/64"
        ];
      }
      # netcup (IPv6-only): Der direkte Pfad aus dem Heimnetz ist auf IP-
      # Ebene unterbrochen (aus RackNerd erreichbar, aus dem Heimnetz 100 %
      # Loss auf 2a03:4000:2:2ec::/64). wg0 läuft deshalb durch NetBird
      # (modules/vpn/netbird-k3s.nix). Die Overlay-Adresse plus die von
      # Cilium zugewiesene Pod-CIDR der Node eintragen (_cidr_ steht erst
      # nach dem Beitritt fest, z. B. 6306::/64).
      # Public Key nach dem ersten Boot auslesen:
      #   sudo cat /etc/wireguard/wg0.key | wg pubkey   # auf netcup
      # NetBird-Adresse (fd7b:a4f0:71c6:c2f6:…) im NetBird-Panel unter
      # Peers -> netcup ablesen; IPv6 in eckigen Klammern.
      # Die Overlay-Adresse plus die von Cilium zugewiesene Pod-CIDR der Node
      # eintragen (_cidr_ steht erst nach dem Beitritt fest, z. B. 6306::/64).
      # Public Key nach dem ersten Boot auslesen:
      #   sudo cat /etc/wireguard/wg0.key | wg pubkey   # auf netcup
      # {
      #   publicKey = "…";
      #   endpoint = "[<NETBIRD-IPV6-NETCUP>]:51820";
      #   persistentKeepalive = 25;
      #   allowedIPs = [
      #     "fd42:7::5/128"
      #     "2a02:21b4:8c69:6306::/64"
      #   ];
      # }
    ];
  };

  # Build-Server: erlaubt transparente Emulation für aarch64-Hosts
  # (Raspberry Pis, Xiaomi) – echte Cross-Compiles via remote Builder sind
  # schneller, siehe README.
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  # Remote-Builder: erlaubt Build-Jobs von anderen Maschinen, z. B.
  #   nixos-rebuild switch --flake .#xiaomi-begonia \
  #     --target-host root@begonia --build-host mal-2@nixda
  # (oder per builders = "ssh://mal-2@nixda aarch64-linux" im nix.conf des Clients)
  nix.settings.trusted-users = [ "mal-2" ];

  # GitHub-Zugriff (privates Nixxen-Repo) über die Host-Identität: der
  # ed25519-Host-Key ist als read-only Deploy-Key bei GitHub registriert.
  # → Kanonische Datei, kein anonymer State-Key in /etc/ssh.
  # Achtung: regeneriert sich der Host-Key (Neuinstallation/Impermanence),
  # muss der Deploy-Key in GitHub neu registriert werden.
  environment.etc."ssh/ssh_config.d/github-deploy.conf".text = ''
    Host github.com
      IdentityFile /etc/ssh/ssh_host_ed25519_key
      IdentitiesOnly yes
  '';

  # Xiaomi ist per USB-Tethering (Ethernet over USB) angeschlossen:
  # Auf dem Handy "USB-Tethering" aktivieren → Interface usb0.
  # Standardmäßig holt sich jeder Interface per DHCP eine Adresse.
  # Für einen stabilen k3s-Betrieb besser statisch, z. B.:
  # networking.interfaces.usb0.ipv4.addresses = [{
  #   address = "192.168.42.2";
  #   prefixLength = 24;
  # }];
}
