# Genau ein NetBird-Node-Daemon als Underlay fuer k3s/Cilium.
#
# Der netbird-operator startet fuer Routing, Agent Network usw. eigene
# Pod-Clients. Diese Optionen betreffen ausschliesslich den Node selbst.
{
  config,
  lib,
  ...
}:

let
  cfg = config.services.nixxen.netbird;
in
{
  options.services.nixxen.netbird = {
    enable = lib.mkEnableOption "NetBird-Underlay auf diesem Node";

    setupKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/secrets/netbird/setup-key";
      description = "Datei mit dem Setup-Key der Gruppe k3s-nodes (nicht im Nix-Store).";
    };

    # Getrennter, expliziter Cutover: Erst alle Nodes onboarden und deren
    # zugewiesene Adressen eintragen, danach k3sNode auf allen Hosts setzen.
    k3sNode = lib.mkEnableOption "NetBird-Adresse als k3s/Cilium-Node-IP und ULA-Pod-Netz";
    address = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "fd7b:a4f0:71c6:c2f6:c156:1ee2:377b:fa2e";
      description = "Vom NetBird-Management zugewiesene IPv6-Adresse dieses Peers.";
    };

    controlPlaneAddress = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "NetBird-IPv6 von nixda; auf Agents fuer k3s, CoreDNS und NAT64 nötig.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = !cfg.k3sNode || cfg.address != null;
          message = "services.nixxen.netbird.address muss vor netbird.k3sNode gesetzt werden.";
        }
        {
          assertion = !cfg.k3sNode || config.services.k3s.role != "agent" || cfg.controlPlaneAddress != null;
          message = "Auf k3s-Agents muss netbird.controlPlaneAddress vor dem k3sNode-Cutover gesetzt werden.";
        }
      ];
      # Default-Client = netbird.service, wt0, /var/lib/netbird. Damit
      # uebernimmt NixOS auch einen bereits manuell onboardeten Peer ohne
      # zweiten Daemon oder neues State-Verzeichnis.
      services.netbird = {
        enable = true;
        clients.default = {
          port = 51830;
          login = {
            enable = true;
            setupKeyFile = cfg.setupKeyFile;
          };
        };
      };

      # Die NetBird-Policy k3s-node-mesh begrenzt die erreichbaren Quellen
      # bereits auf k3s-nodes. Kubelet/Cilium duerfen auf diesem Interface
      # daher wie bisher auf wg0/LAN miteinander sprechen.
      networking.firewall = {
        trustedInterfaces = [ "wt0" ];
        checkReversePath = "loose";
      };
    })

    (lib.mkIf (cfg.enable && cfg.k3sNode) {
      services.k3s.nodeIP = lib.mkOverride 40 cfg.address;

      # NAT64 bleibt in Phase 1+2 auf nixda. Cilium baut nur Pod-Routen;
      # fuer das oeffentliche NAT64-/96 braucht jeder Remote-Node diese Route.
      networking.interfaces.wt0.ipv6.routes = lib.mkIf (config.services.k3s.role == "agent") [
        {
          address = "2a02:21b4:8c69:63ff::";
          prefixLength = 96;
          via = cfg.controlPlaneAddress;
        }
      ];
    })
  ];
}
