# NetBird als Underlay für die k3s-Nodes.
#
# Zweck (2026-12-21): Der Pfad Heimnetz <-> netcup ist auf IP-Ebene
# unterbrochen (aus RackNerd erreichbar, aus dem Heimnetz 100 % Loss auf
# 2a03:4000:2:2ec::/64). NetBird stellt über seine Relay-Pools (TLS/443,
# IPv6-fähig) eine Verbindung her, wo direktes WireGuard scheitert.
#
# Design A: NetBird ist nur das Transportnetz. Das bestehende WireGuard-
# Overlay (modules/vpn/wireguard.nix) und damit die ganze k3s-Konfiguration
# (Node-IPs fd42:7::x, TLS-SANs, Cilium-Routen) bleiben unverändert; die
# WireGuard-Endpoints zeigen auf NetBird-Adressen.
#
# Abschottung: Die Nodes landen per Setup-Key in der NetBird-Gruppe
# "k3s-nodes", die ausschließlich die Policy "k3s-node-mesh" hat (siehe
# notes/summaries/netbird-k3s-underlay.md). Kein Agent Network, kein App
# Access, keine Verbindung zu den Alt-Peers.
#
# Der Setup-Key liegt als Datei vor (sops-nix: /var/lib/secrets/netbird/
# setup-key) und wird dem Service als Credential übergeben -- der Key steht
# damit nie in der /nix/store.
{ config, lib, ... }:
let
  cfg = config.services.nixxen.netbird;
in
{
  options.services.nixxen.netbird = {
    enable = lib.mkEnableOption "NetBird-Underlay für k3s-Nodes";

    setupKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/secrets/netbird/setup-key";
      description = "Datei mit dem Setup-Key der NetBird-Gruppe k3s-nodes.";
    };

    managementUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://api.netbird.io";
    };
  };

  config = lib.mkIf cfg.enable {
    services.netbird = {
      enable = true;
      clients.k3s = {
        interface = "nb-k3s";
        port = 51830;
        hardened = false;
        ui.enable = false;
        login = {
          enable = true;
          setupKeyFile = cfg.setupKeyFile;
        };
        config = {
          ManagementURL = cfg.managementUrl;
          AdminURL = "https://app.netbird.io";
          # netcup ist IPv6-only: STUN (IPv4-only) würde nur Zeit verlieren,
          # der Peer ist ohnehin nur über das Relay erreichbar. Da alle
          # k3s-nodes ihre öffentliche Adresse hinter NAT/Relay haben,
          # schalten wir Hole-Punching für diesen Client ab.
          # Hinweis: Der Client versucht trotzdem STUN, ignoriert aber
          # Fehler. Das hier ist also nur Dokumentation.
          RosenpassEnabled = false;
        };
      };
    };

    # Die NetBird-Adresse ist für die Hosts selbst irrelevant (wg0 trägt
    # die Cluster-Adressen); sie darf aber nicht als Default-Route oder DNS
    # eingesetzt werden. NetBird setzt per Default keine Routen für Peers
    # ohne Network/Routes, und die Namensauflösung übernimmt weiterhin
    # systemd-resolved (siehe network.nix / common).
    networking.firewall.trustedInterfaces = [ "nb-k3s" ];
  };
}
