# WireGuard-Overlay für den k3s-Cluster
#
# nixda ist der Hub (10.42.7.1), alle Worker verbinden sich von sich aus raus
# (funktioniert damit auch hinter NAT, PersistentKeepalive hält die Verbindung).
# k3s läuft dann komplett über wg0 (siehe --flannel-iface in den k3s-Modulen).
#
# Der Private Key wird pro Host einmalig erzeugt und liegt persistent unter
# /etc/wireguard/wg0.key (Service "wireguard-key", vor networkd).
# PubKey für die Gegenseite auslesen:
#   sudo cat /etc/wireguard/wg0.key | wg pubkey
# Später sauberer: per sops-nix ausrollen.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.nixxen.wireguard;
in
{
  options.services.nixxen.wireguard = {
    enable = lib.mkEnableOption "WireGuard-Overlay für k3s";

    role = lib.mkOption {
      type = lib.types.enum [
        "server"
        "client"
      ];
      description = "server = Hub auf nixda, client = Worker.";
    };

    address = lib.mkOption {
      type = lib.types.str;
      description = "Eigene Adresse im Overlay, z. B. 10.142.7.1/24.";
    };

    extraAddresses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Zusätzliche eigene Adressen, z. B. ein IPv6-ULA für Remote-Nodes.";
    };

    listenPort = lib.mkOption {
      type = lib.types.port;
      default = 51820;
    };

    # Läuft wg0 durch einen weiteren Tunnel (NetBird: MTU 1280), muss hier
    # Platz für den äußeren WireGuard-Header bleiben: 1280 - 60 = 1220.
    # Direkt auf dem Uplink passt der Kernel-MTU-Wert (1500) automatisch.
    mtu = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.u16;
      default = null;
      description = "MTU für wg0; null = Kernel-Default.";
    };

    # --- server ---
    peers = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default = [ ];
      description = ''
        Worker-Peers: [{ publicKey, allowedIPs }].
      '';
      example = [
        {
          publicKey = "wGh7…=";
          allowedIPs = [ "10.142.7.2/32" ];
        }
      ];
    };

    # --- client ---
    endpoint = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "nixda.home.arpa:51820";
    };

    allowedIPs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "10.142.7.0/24" ];
      description = "Zielnetze hinter dem Hub; wird nur bei Clients verwendet.";
    };

    serverPublicKey = lib.mkOption {
      type = lib.types.str;
      default = "TODO-PUBKEY-NIXDA";
    };
  };

  config = lib.mkIf cfg.enable {
    networking.wireguard.interfaces.wg0 = {
      inherit (cfg) listenPort;
      ips = [ cfg.address ] ++ cfg.extraAddresses;
      inherit (cfg) mtu;

      # Mit networkd muss der Key als Datei vorliegen (generatePrivateKeyFile
      # geht dort nicht). Erzeugung beim ersten Aktivieren, danach persistent:
      privateKeyFile = "/etc/wireguard/wg0.key";

      peers =
        if cfg.role == "server" then
          cfg.peers
        else
          [
            {
              publicKey = cfg.serverPublicKey;
              allowedIPs = cfg.allowedIPs;
              endpoint = cfg.endpoint;
              # Handy/Pi hinter NAT: hält den Tunnel offen
              persistentKeepalive = 25;
            }
          ];
    };

    # Key einmalig erzeugen (persistent), falls noch nicht vorhanden.
    # PubKey danach auslesen:
    #   sudo cat /etc/wireguard/wg0.key | wg pubkey
    systemd.services.wireguard-key = {
      description = "WireGuard Private Key für wg0";
      wantedBy = [ "multi-user.target" ];
      before = [ "systemd-networkd.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        if [ ! -s /etc/wireguard/wg0.key ]; then
          mkdir -p /etc/wireguard
          chmod 700 /etc/wireguard
          ${pkgs.wireguard-tools}/bin/wg genkey > /etc/wireguard/wg0.key
          chmod 600 /etc/wireguard/wg0.key
          echo "wireguard: neuen Private Key für wg0 erzeugt"
        fi
      '';
    };

    networking.firewall = {
      # Server: WG-Port von außen erreichbar machen
      allowedUDPPorts = lib.mkIf (cfg.role == "server") [ cfg.listenPort ];
      # Overlay-Verkehr ist vertrauenswürdig (VXLAN läuft getunnelt über wg0)
      trustedInterfaces = [ "wg0" ];
    };
  };
}
