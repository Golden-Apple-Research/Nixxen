{
  config,
  lib,
  pkgs,
  ...
}:

let
  netbird = config.services.nixxen.netbird;
  netbirdCutover = netbird.enable && netbird.k3sNode;
  sopsToken = config.services.nixxen.sopsK3sToken;
in
{
  options.services.nixxen.sopsK3sToken = {
    enable = lib.mkEnableOption "k3s-Join-Token ueber sops-nix bereitstellen";

    sopsFile = lib.mkOption {
      type = lib.types.path;
      default = ../../secrets/k3s.yaml;
      description = "SOPS-verschluesselte YAML-Datei mit dem Schluessel 'token' (node-token von nixda).";
    };
  };

  config = lib.mkMerge [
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

        # Kubelet-API (10250) fuer lokale Pods freigeben, auch wenn ein Host
        # allowedTCPPorts per mkForce einschraenkt (netcup: [ 22 ]). Pods
        # greifen z. B. ueber die eigene Node-IP auf kubelet :10250 zu.
        # Wirkt nur auf Pod-veths (lxc*), nicht auf oeffentliche Interfaces.
        extraInputRules = ''
          iifname "lxc*" tcp dport 10250 accept
        '';

        extraForwardRules = ''
          iifname "lxc*" accept
          oifname "lxc*" accept
        '';
      };
    }

    (lib.mkIf sopsToken.enable {
      # k3s laeuft als root und liest /run/secrets/k3s-token beim Start.
      # sops-nix legt das Secret in der Activation-Phase an (vor dem Start der
      # Units). Entschluesselt wird auf dem Host mit dessen SSH-Host-Key
      # (sops.age.sshKeyPaths Default in sops-nix).
      sops.secrets.k3s-token = {
        sopsFile = sopsToken.sopsFile;
        key = "token";
        mode = "0400";
      };
      services.k3s.tokenFile = config.sops.secrets.k3s-token.path;
    })

    # Mit Cilium VXLAN (routingMode: tunnel) laufen Pod-zu-Pod-Pakete zwischen
    # NetBird-Peers in VXLAN ueber wt0 (Aussen-IP = NetBird-IPv6, von NetBird ACLs
    # akzeptiert). Pod-zu-Host-Socket-Pakete (z. B. kube-apiserver Backend
    # fd7b:...:6443) werden von Cilium aber nicht getunnelt, sondern roh ueber die
    # Host-Routingtabelle auf wt0 geleitet — dort verwirft NetBird die Pod-Quell-IP.
    # Deshalb nur diesen unverkapselten Restverkehr auf die NetBird-IP maskieren.
    (lib.mkIf (netbird.enable && lib.hasPrefix "fd7b:" (toString (config.services.k3s.nodeIP or ""))) {
      systemd.services.k3s-wt0-pod-snat = {
        description = "SNAT nicht-gekapselter Pod-Verkehr auf wt0 zu Host-Sockets";
        wantedBy = [ "multi-user.target" ];
        after = [ "netbird.service" ];
        path = [ pkgs.nftables pkgs.iproute2 ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          nft delete table ip6 k3s_wt0_pod_snat 2>/dev/null || true
          nft add table ip6 k3s_wt0_pod_snat
          nft "add chain ip6 k3s_wt0_pod_snat postrouting { type nat hook postrouting priority srcnat; policy accept; }"
          nft add rule ip6 k3s_wt0_pod_snat postrouting oifname "wt0" ip6 saddr 2a02:21b4:8c69:6304::/62 masquerade
        '';
      };
    })
  ];
}
