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
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Management-URL für Self-Hosting, z. B. "https://netbird.example.com:443".
        null = NetBird Cloud (api.netbird.io). Der Client erwartet in der
        Config-Datei kein String, sondern ein url.URL-Objekt; dieses Modul
        baut es aus Scheme und Host, sobald hier etwas gesetzt ist.
      '';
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
          # NetBird Cloud braucht weder ManagementURL noch AdminURL: der
          # Client trägt die Defaults selbst ein. Für Self-Hosted entsteht
          # das url.URL-Objekt aus Scheme/Host -- ein String führt zu
          # "cannot unmarshal string into Go struct field ManagementURL".
        }
        // (lib.optionalAttrs (cfg.managementUrl != null) {
          ManagementURL = {
            Scheme = lib.head (lib.splitString "://" cfg.managementUrl);
            Host = lib.last (lib.splitString "://" cfg.managementUrl);
          };
        });
        # Rosenpass (Post-Quantum) bleibt aus: nur per "netbird up"-Flag
        # setzbar und fuer den Relay-Transport ohne Mehrwert.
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
