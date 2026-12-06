# k3s Agent (Worker) – läuft auf rpi4-4g, rpi4-8g und xiaomi-begonia
{
  config,
  lib,
  pkgs,
  ...
}:

{
  services.k3s = {
    enable = true;
    role = "agent";

    # Control Plane ist nixda. Bewusst per IPv6-Literal statt
    # nixda.home.arpa: der Agent startet früh im Boot, dann ist mDNS/DNS oft
    # noch nicht da — der Node bliebe NotReady, bis der Name auflösbar ist.
    serverAddr = lib.mkDefault "https://[2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2]:6443";

    # Token vom Server holen und auf den Worker kopieren:
    #   sudo cat /var/lib/rancher/k3s/server/node-token   # auf nixda
    # TODO: per sops-nix als Secret ausrollen (siehe README)
    tokenFile = lib.mkDefault "/var/lib/secrets/k3s/token";

    # Kein flannel mehr (Cilium, siehe modules/k3s/server.nix).
    #
    # Single-Stack IPv6: jeder Agent braucht seine eigene IPv6 als node-ip,
    # sonst nimmt das kubelet IPv4 als primäre Familie. Pro Host setzen,
    # z. B. hosts/rpi4-4g/default.nix:
    #   services.k3s.nodeIP = "2a02:21b4:8c69:6300:<iid>";
    nodeIP = lib.mkDefault null;

    # Zone = L2-Domäne/Site. Default für alle Heim-Hosts (nixda, rpi4-4g,
    # rpi4-8g, xiaomi-begonia); racknerd übersteuert auf "wan".
    # kubernetes.io/arch setzt das kubelet selbst — kein Custom-Label nötig.
    nodeLabel = lib.mkDefault [
      "topology.kubernetes.io/zone=lan"
      "homelab.0x84.ch/network=lan"
    ];

    extraFlags = lib.mkDefault "";
  };

  networking.firewall = {
    # Cilium Native Routing nutzt asymmetrische veth-/Host-Pfade. Striktes
    # rpfilter verwirft sonst z. B. Pod -> eigenes Kubelet bereits im Mangle.
    checkReversePath = "loose";
    allowedTCPPorts = [
      10250 # Kubelet
      4240 # Cilium health
      4244 # Hubble Peer (Hubble Relay -> Cilium Agent)
    ];
    allowedUDPPorts = [
      51820 # wg
      51821 # wg
    ];
    # Cilium: der Proxy-Pfad (Cilium Gateway/Envoy, L7-Policies) läuft über
    # cilium_host/cilium_net in die Input-Chain. Ohne trustedInterfaces
    # verwirft die Firewall (policy drop) genau diese Pakete — Symptom auf
    # rpi4-4g/racknerd (2026-12-05): TCP-Connect zur Gateway-VIP klappt,
    # danach kommt nie eine Antwort (Envoy sieht die Verbindung nicht),
    # OIDC-Discovery der oauth2-proxies läuft in den Timeout. Von nixda
    # und aus dem Host-Netz ging es, weil dort die Server-Firewall greift
    # (modules/k3s/server.nix hat genau diese Ausnahmen seit 2026-11-27).
    # Gleiche TODOs wie beim Server: auf nötige Ports einschränken.
    trustedInterfaces = [
      "cilium_host"
      "cilium_net"
    ];
    # checkReversePath = "loose";
    # Gleiches Bild wie beim Server (Kommentar dort, 2026-11-29): NixOS-rpfilter
    # prüft bei "loose" auch den FWMark (fib saddr . mark); der Cilium-
    # Proxy-Mark leitet die Prüfung in die TPROXY-Tabelle und die Quelle
    # gilt fälschlich als nicht routingfähig -> rpfilter-Drop. Deshalb
    # markierte Pakete in nixos-fw-rpfilter überspringen. Nativ per nft
    # (iptables-nft-Backend, siehe Hinweis zum ip6tables-Problem in
    # server.nix); absoluter Pfad, da nft nicht im PATH der Firewall-Unit.
    # Dazu die DNS-Freigabe Pod -> Host (CoreDNS forwarded externe Zonen auf
    # unbound/DNS64 auf nodeIPv6:53, kommt via lxc+ in der Input-Chain an).
    extraCommands = ''
      "${pkgs.nftables}/bin/nft" insert rule ip6 mangle nixos-fw-rpfilter mark and 0xf00 != 0x0 counter return

      ip6tables -A nixos-fw -i lxc+ -p udp --dport 53 -j nixos-fw-accept
      ip6tables -A nixos-fw -i lxc+ -p tcp --dport 53 -j nixos-fw-accept
    '';
    # extraForwardRules gilt NUR fuer backend = "nftables" und wird hier
    # (iptables-nft) still ignoriert — harmlos, aber wirkungslos.
    # 8472/udp (Flannel VXLAN) entfällt — Cilium, routingMode=native.
    # forward-chain hat policy drop: Cilium-veths explizit erlauben.
    extraForwardRules = ''
      iifname "lxc*" accept
      oifname "lxc*" accept
    '';
  };
}
