# k3s Server (Control Plane) – läuft auf nixda
{
  config,
  lib,
  pkgs,
  ...
}:

let
  netbird = config.services.nixxen.netbird;
  netbirdCutover = netbird.enable && netbird.k3sNode;
  podCIDR = if netbirdCutover then "fd42:4b33::/56" else "2a02:21b4:8c69:6304::/62";
  serviceCIDR = if netbirdCutover then "fd42:4b33:ff00::/112" else "2a02:21b4:8c69:6308::/112";
  clusterDNS = if netbirdCutover then "fd42:4b33:ff00::a" else "2a02:21b4:8c69:6308::a";
in
{
  services.k3s = {
    enable = true;
    role = "server";

    extraFlags = lib.concatStringsSep " " (
      [
        # HA-Setup mit eingebettetem etcd, falls später weitere Server dazukommen:
        "--cluster-init"

        # --- CNI & Proxy: Cilium übernimmt beides (k3s/PLAN-cilium-ipv6.md) ---
        "--flannel-backend=none"
        "--disable-network-policy" # sonst blockiert k3s die NetworkPolicy-CRDs
        "--disable-kube-proxy" # eBPF kube-proxy-replacement
        "--disable=traefik" # ersetzt durch Cilium Gateway API
        "--disable=servicelb" # Cilium LB-IPAM + NetBird

        "--cluster-cidr=${podCIDR}"
        "--service-cidr=${serviceCIDR}"
        "--cluster-dns=${clusterDNS}"
        # Default node-cidr-mask-size-ipv6=/64 passt zu beiden Pod-CIDRs.
        # node-ip steht NICHT hier, sondern als services.k3s.nodeIP unten
        # (k3s reicht es selbst an das kubelet weiter).

        "--tls-san=nixda.home.arpa"
        "--tls-san=2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2"
        "--tls-san=fd42:7::1"
      ]
      # NetBird-SAN sobald netbird.address bekannt ist — auch vor dem
      # k3sNode-CIDR-Cutover, damit Agents die API bereits direkt ueber
      # wt0 (NetBird-IPv6 statt wg0) erreichen koennen.
      ++ lib.optionals (netbird.enable && netbird.address != null) [
        "--tls-san=${netbird.address}"
        "--tls-san=nixda.netbird.cloud"
      ]
      ++ [
        # --- OIDC-Auth am API-Server (Keycloak, Headlamp) ---
        # Headlamp leitet den User-OIDC-Token als Bearer direkt an den
        # API-Server weiter; ohne diese Flags gibt der Server 401.
        "--kube-apiserver-arg=oidc-issuer-url=https://auth.intra.0x84.ch/realms/0x84-ch"
        "--kube-apiserver-arg=oidc-client-id=headlamp"
        "--kube-apiserver-arg=oidc-username-claim=email"
        "--kube-apiserver-arg=oidc-groups-claim=groups"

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

      ]
    );

    # --- Node-Adresse & Labels deklarativ --------------------------------
    # k3s setzt das kubelet-Flag aus cfg.NodeIP selbst
    # (pkg/daemons/agent/agent_linux.go: argsMap["node-ip"] = cfg.NodeIP),
    # ein zusätzliches --kubelet-arg=node-ip=… ist redundant. Ohne node-ip
    # nimmt das kubelet IPv4 als primäre Familie — im IPv6-only-Cluster falsch.
    #
    # ACHTUNG: das ist eine EUI-64-SLAAC-Adresse aus der br0-MAC. Sie bleibt
    # nur stabil, weil br0 in hosts/nixda/ethernet-gateway.nix auf eno1s MAC
    # gepinnt ist (dieser Wert hier ist die IPv6 zu 98:e7:f4:bd:b6:a2).
    # Ändert sich die br0-MAC, zeigt node-ip ins Leere → k3s-Restart-Loop
    # (2026-12-05). Dann hier und in den tls-san-Zeilen nachziehen.
    nodeIP = lib.mkIf (!netbirdCutover) "2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2";

    # Zone = L2-Domäne/Site, nicht Provider-Zone: nixda und rpi4 hängen am
    # selben Mikrotik, racknerd nicht. CoreDNS nutzt die Zone bereits als
    # topologySpread-Key (Zone: ScheduleAnyway) und DNS soll nicht über den
    # WireGuard-VPS laufen. Die Architektur steht schon als
    # kubernetes.io/arch=amd64|arm64 am Node (setzt das kubelet selbst) —
    # dafür braucht es kein eigenes Label.
    nodeLabel = [
      "topology.kubernetes.io/zone=lan"
      "homelab.0x84.ch/network=lan"
    ];

  };

  # R2-Credentials für die etcd-Snapshots. Datei root-only auf nixda anlegen
  # (nicht ins Git!):  /root/secrets/k3s-etcd-s3.env
  #   AWS_ACCESS_KEY_ID=<r2-access-key>
  #   AWS_SECRET_ACCESS_KEY=<r2-secret-key>
  # Test: k3s etcd-snapshot save --etcd-s3 … (oder auf den Cron warten und
  # `k3s etcd-snapshot ls` prüfen).
  # "-"-Präfix: Datei ist optional, k3s startet auch ohne (dann schlagen nur
  # die S3-Snapshots fehl, bis die Credentials angelegt sind).
  #
  # TODO(sops): sobald sops-nix konfiguriert ist (hosts/common/default.nix
  # importiert es schon), das Secret als Template rendern und stattdessen
  #   services.k3s.environmentFile = config.sops.secrets."k3s-etcd-s3.env".path;
  # setzen — gleiche Wirkung, aber im Nix-Management. Achtung: die Option ist
  # `nullOr path` und kennt KEIN "-"-Präfix; fehlt die Datei, startet die Unit
  # nicht mehr. Deshalb erst umstellen, wenn das sops-Secret existiert.
  systemd.services.k3s.serviceConfig.EnvironmentFile = lib.mkDefault "-/root/secrets/k3s-etcd-s3.env";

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
      4244 # Hubble Peer (Hubble Relay -> Cilium Agent)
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
    # Reverse-Path-Filter: Pakete vom Pod kommen über lxc* herein, die Route
    # zurück zeigt auf cilium_host → der strikte Check (fib saddr . iif)
    # verwirft sie schon im mangle-PREROUTING. Gemessen: rpfilter-drop-Counter
    # steigt, Input-Chain-Drops bleiben 0, Ping 100 % loss; mit gestoppter
    # Firewall 0 % loss (2026-11-27). "loose" prüft nur noch, ob überhaupt
    # eine Route zur Quelle existiert — asymmetrisches Cilium-Routing ok.
    checkReversePath = "loose";
    # DNS für Pods: CoreDNS forwarded externe Zonen auf unbound (DNS64) auf
    # nodeIPv6:53. Das ist Pod→Host-Traffic und kommt via lxc* in der
    # Input-Chain an — ohne diese Freigabe läuft jede externe Auflösung in
    # einen Timeout, während cluster.local weiterhin funktioniert.
    # extraCommands (nicht extraInputRules), weil Backend = iptables-nft.
    extraCommands = ''
      # Cilium-TPROXY/Gateway: NixOS rpfilter nutzt bei "loose" auch den
      # FWMark (fib saddr . mark). Der Proxy-Mark leitet die Prüfung in die
      # lokale TPROXY-Routing-Tabelle und die Quelle gilt faelschlich als
      # nicht routingfaehig. Gemessen: genau zwei IPv6-rpfilter-Drops pro
      # Request, Envoy wiederholt SYN-ACK, OIDC laeuft in einen Timeout
      # (2026-11-29). Marks entstehen lokal im Cilium-Datenpfad und kommen
      # nicht als Paketmerkmal von ausserhalb; nur diese Pakete ausnehmen.
      #
      # Nativ per nft statt `ip6tables -m mark`: unter 26.11 brach die
      # ip6tables-Variante den Firewall-Start mit "No chain/target/match by
      # that name" ab (2026-12-05), waehrend dasselbe Binary interaktiv
      # durchlief. iptables-nft legt seine Ketten als <family> <table>
      # <chain> an, hier also ip6 mangle nixos-fw-rpfilter — dieselbe Regel
      # (Mark-Bits 8-11 gesetzt -> rpfilter ueberspringen), ohne xtables-
      # Compat. Absoluter Pfad: nft liegt nicht im PATH des Firewall-Units.
      "${pkgs.nftables}/bin/nft" insert rule ip6 mangle nixos-fw-rpfilter mark and 0xf00 != 0x0 counter return

      ip6tables -A nixos-fw -i lxc+ -p udp --dport 53 -j nixos-fw-accept
      ip6tables -A nixos-fw -i lxc+ -p tcp --dport 53 -j nixos-fw-accept

      # DNS aus dem Pod-Netz (2a02:...:6304::/62 = alle Node-Pod-CIDRs) an
      # unbound auf nodeIPv6:53. Die lxc+-Regeln oben greifen nur fuer Pods
      # auf nixda selbst; CoreDNS auf rpi4-4g/racknerd kommt ueber eno1/wg0
      # herein und lief ohne diese Freigabe in einen Timeout. Befund
      # 2026-12-05: externe Aufloesung aus rpi4-Pods scheiterte (CoreDNS
      # "read udp ... ->[nixda]:53: i/o timeout", LibreChat-Cold-Start mit
      # "querySrv ESERVFAIL _mongodb._tcp...mongodb.net"), waehrend
      # racknerd ueber die wg0-Trust-Regel weiterhin aufloeste.
      ip6tables -A nixos-fw -s ${podCIDR} -p udp --dport 53 -j nixos-fw-accept
      ip6tables -A nixos-fw -s ${podCIDR} -p tcp --dport 53 -j nixos-fw-accept
    '';

  };
}
