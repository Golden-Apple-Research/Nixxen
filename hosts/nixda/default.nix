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

  # WireGuard-Hub für den k3s-Cluster (Client-Peers unten eintragen)
  services.nixxen.wireguard = {
    enable = true;
    role = "server";
    address = "10.142.7.1/24";
    extraAddresses = [ "fd42:7::1/64" ];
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

  # DNS64 für das IPv6-only k3s-Cluster: Pods können keine IPv4-DNS-Upstreams
  # erreichen (Cilium enable-ipv4=false) und IPv4-only-Ziele (github.com!) nur
  # via NAT64. Unbound synthetisiert AAAA aus A mit dem Jool-pool6-Prefix
  # (2a02:21b4:8c69:63ff::/96) und forwarded sonst auf den Mikrotik.
  # CoreDNS forwardet hierher (LAN-IPv6), nicht mehr auf /etc/resolv.conf.
  services.unbound = {
    enable = true;
    settings = {
      server = {
        interface = [ "127.0.0.1" "::1" "2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2" ];
        access-control = [
          "127.0.0.0/8 allow"
          "::1/128 allow"
          "2a02:21b4:8c69:6304::/62 allow"   # Pod-CIDR
          "2a02:21b4:8c69:6308::/112 allow"  # Service-CIDR
        ];
        # dns64-Modul muss VOR validator/iterator in der Chain stehen
        module-config = "dns64 validator iterator";
      };
      dns64.prefix = "2a02:21b4:8c69:63ff::/96";  # = jool pool6
      forward-zone = [{
        name = ".";
        forward-addr = [ "192.168.88.1" "1.1.1.1" ];  # Mikrotik, Fallback
      }];
    };
  };

  # nixda selbst nutzt den lokalen Unbound (profitiert ebenfalls von DNS64)
  networking.nameservers = [ "::1" "127.0.0.1" ];
  networking.firewall.allowedTCPPorts = [ 53 ];
  networking.firewall.allowedUDPPorts = [ 53 ];

  # Xiaomi ist per USB-Tethering (Ethernet over USB) angeschlossen:
  # Auf dem Handy "USB-Tethering" aktivieren → Interface usb0.
  # Standardmäßig holt sich jeder Interface per DHCP eine Adresse.
  # Für einen stabilen k3s-Betrieb besser statisch, z. B.:
  # networking.interfaces.usb0.ipv4.addresses = [{
  #   address = "192.168.42.2";
  #   prefixLength = 24;
  # }];
}
