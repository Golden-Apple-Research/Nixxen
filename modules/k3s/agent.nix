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
    # 8472/udp (Flannel VXLAN) entfällt — Cilium, routingMode=native.
    # forward-chain hat policy drop: Cilium-veths explizit erlauben.
    extraForwardRules = ''
      iifname "lxc*" accept
      oifname "lxc*" accept
    '';
  };
}
