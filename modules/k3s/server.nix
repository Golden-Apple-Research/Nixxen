# k3s Server (Control Plane) – läuft auf nixda
{
  config,
  lib,
  pkgs,
  ...
}:

{
  services.k3s = {
    enable = true;
    role = "server";

    extraFlags = lib.concatStringsSep " " [
      # kubectl als normaler User nutzbar
      "--write-kubeconfig-mode=0644"
      # HA-Setup mit eingebettetem etcd, falls später weitere Server dazukommen:
      "--cluster-init"

      # --- CNI & Proxy: Cilium übernimmt beides (k3s/PLAN-cilium-ipv6.md) ---
      "--flannel-backend=none"
      "--disable-network-policy" # sonst blockiert k3s die NetworkPolicy-CRDs
      "--disable-kube-proxy" # eBPF kube-proxy-replacement
      "--disable=traefik" # ersetzt durch Cilium Gateway API
      "--disable=servicelb" # Cilium LB-IPAM + NetBird

      # --- Single-Stack IPv6 aus dem ISP-/56 2a02:21b4:8c69:6300::/56 ---
      "--cluster-cidr=2a02:21b4:8c69:6304::/62" # 4× /64 für Nodes
      "--service-cidr=2a02:21b4:8c69:6308::/112"
      "--cluster-dns=2a02:21b4:8c69:6308::a"
      # Kein --node-cidr-mask-size-ipv6: das ist ein
      # kube-controller-manager-Flag (k3s kennt es nur via
      # --kube-controller-manager-arg) und der Default für IPv6 ist /64 —
      # passt zu cluster-cidr /62 (4× /64 für Nodes).
      # kubelet nimmt sonst IPv4 als primäre Familie
      "--node-ip=2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2"
      "--kubelet-arg=node-ip=2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2"

      "--tls-san=nixda.home.arpa"
      "--tls-san=2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2"

      # --- etcd-Snapshots nach Cloudflare R2 (Backup, kein HA) ---
      # Funktioniert nur mit embedded etcd (--cluster-init).
      # Credentials NICHT als Flag (wären in `ps` sichtbar), sondern als
      # AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY via EnvironmentFile unten.
      "--etcd-s3"
      "--etcd-s3-bucket=k3s-etcd-backup"
      # Endpoint ohne Scheme und ohne Bucket-Pfad
      "--etcd-s3-endpoint=8127ef0cafc58349bdc302743e2cae29.eu.r2.cloudflarestorage.com"
      "--etcd-s3-region=auto"
      "--etcd-snapshot-schedule-cron=0 */6 * * *"
      "--etcd-s3-retention=10"
      "--etcd-s3-timeout=5m"
    ];

    # Node-Token für die Agenten auslesen (auf nixda):
    #   sudo cat /var/lib/rancher/k3s/server/node-token
    # TODO: Token per sops-nix auf alle Worker ausrollen (siehe README)
  };

  # R2-Credentials für die etcd-Snapshots. Datei root-only auf nixda anlegen
  # (nicht ins Git!):  /root/secrets/k3s-etcd-s3.env
  #   AWS_ACCESS_KEY_ID=<r2-access-key>
  #   AWS_SECRET_ACCESS_KEY=<r2-secret-key>
  # Test: k3s etcd-snapshot save --etcd-s3 … (oder auf den Cron warten und
  # `k3s etcd-snapshot ls` prüfen).
  # "-"-Präfix: Datei ist optional, k3s startet auch ohne (dann schlagen nur
  # die S3-Snapshots fehl, bis die Credentials angelegt sind).
  systemd.services.k3s.serviceConfig.EnvironmentFile =
    lib.mkDefault "-/root/secrets/k3s-etcd-s3.env";

  # kubectl etc. (`k3s kubectl ...`) + Cilium-CLI für die Erstinstallation
  # (`cilium install`) und Diagnose (`cilium status`, `cilium connectivity test`)
  environment.systemPackages = [
    config.services.k3s.package
    pkgs.cilium-cli
    pkgs.nftables # nft list ruleset — die NixOS-Firewall ist nftables
  ];

  # Default-Route kommt per RA vom Mikrotik — ohne accept_ra=2 verwirft der
  # Node die Route, sobald sie abläuft (k3s-Known-Issue, Single-Stack IPv6).
  boot.kernel.sysctl."net.ipv6.conf.all.accept_ra" = 2;

  networking.firewall = {
    allowedTCPPorts = [
      6443 # Kubernetes API
      10250 # Kubelet
      2379 # etcd
      2380 # etcd
      80 # http (Gateway)
      443 # https (Gateway)
      4240 # Cilium health
    ];
    allowedUDPPorts = [
      51820 # wg
      51821 # wg
    ];
    # Cilium: gerouteter Host↔Pod-Pfad läuft über cilium_host. Ohne das
    # verwarf die input-chain (policy drop) Pod-Traffic — Symptom: ping
    # Host→Pod 100 % loss, Pods mit i/o timeout auf die Service-ClusterIP,
    # obwohl Routen und eBPF-Backends korrekt waren (2026-11-27).
    # TODO härten: das erlaubt Pod-Netz → alle Host-Ports. Nach dem Bring-up
    # auf die benötigten Ports einschränken (6443/10250/DNS) und den Rest
    # per CiliumNetworkPolicy regeln.
    trustedInterfaces = [
      "cilium_host"
      "cilium_net"
    ];
    # Pod→Host kommt auf dem jeweiligen lxc*-veth herein, nicht auf
    # cilium_host. Ohne diese Input-Regel blieb der Ping trotz
    # trustedInterfaces bei 100 % loss (Firewall aus → sofort 0 % loss).
    extraInputRules = ''
      iifname "lxc*" accept
    '';
    # 8472/udp (Flannel VXLAN) entfällt: Cilium läuft mit routingMode=native.
    #
    # Achtung: die nftables-Firewall hat in der forward-chain policy drop.
    # Pod-Traffic (Cilium-veths `lxc*`, geroutet `cilium_host`) und
    # NetBird-Zustellungen müssen explizit erlaubt werden, sonst kommt weder
    # Egress noch der Rückweg an.
    extraForwardRules = ''
      iifname "cilium_host" accept
      oifname "cilium_host" accept
      iifname "lxc*" accept
      oifname "lxc*" accept
      iifname "wt0" accept
    '';
  };
}
