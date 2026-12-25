{
  config,
  lib,
  pkgs,
  ...
}:

let
  netbird = config.services.nixxen.netbird;
  netbirdCutover = netbird.enable && netbird.k3sNode;
in
{
  services.k3s = {
    enable = true;
    role = "agent";


    serverAddr = lib.mkMerge [
      (lib.mkIf (!netbirdCutover) (
        lib.mkDefault "https://[2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2]:6443"
      ))
      (lib.mkIf netbirdCutover (lib.mkOverride 40 "https://[${netbird.controlPlaneAddress}]:6443"))
    ];

    tokenFile = lib.mkDefault "/var/lib/secrets/k3s/token";

    nodeIP = lib.mkDefault null;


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

    trustedInterfaces = [
      "cilium_host"
      "cilium_net"
    ];

    extraCommands = ''
      "${pkgs.nftables}/bin/nft" insert rule ip6 mangle nixos-fw-rpfilter mark and 0xf00 != 0x0 counter return

      ip6tables -A nixos-fw -i lxc+ -p udp --dport 53 -j nixos-fw-accept
      ip6tables -A nixos-fw -i lxc+ -p tcp --dport 53 -j nixos-fw-accept
    '';

    extraForwardRules = ''
      iifname "lxc*" accept
      oifname "lxc*" accept
    '';
  };
}
