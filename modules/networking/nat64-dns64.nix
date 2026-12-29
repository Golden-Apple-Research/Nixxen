# NAT64 + DNS64 für den Single-Stack-IPv6-Cluster
#
# Warum: ein IPv6-only-Cluster erreicht IPv4-only-Ziele nicht. Gemessen sind das
# u. a. ghcr.io (Images), github.com (Flux-GitRepository) und der
# Supabase-Session-Pooler (Keycloak/Windmill-DB) — ohne Übersetzung ist der
# Cluster nicht bootstrappbar. Details: k3s/PLAN-cilium-ipv6.md
#
# Aufbau:
#   Pod → CoreDNS → (forward .) → unbound (DNS64) → Mikrotik
#   Pod → 2a02:21b4:8c69:63ff::<v4> → jool (NAT64) → IPv4-Ziel
#
# unbound läuft auf dem Host und hat selbst IPv4 — es fragt die Authoritativen
# direkt über v4 und liefert den Pods synthetische AAAA-Records.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Netzplan aus dem ISP-/56 2a02:21b4:8c69:6300::/56
  lanCIDR = "2a02:21b4:8c69:6300::/64";
  netbird = config.services.nixxen.netbird;
  netbirdCutover = netbird.enable && netbird.k3sNode;
  podCIDR = if netbirdCutover then "fd42:4b33::/56" else "2a02:21b4:8c69:6304::/62";
  nat64Prefix = "2a02:21b4:8c69:63ff::/96";
  # Nach dem Cutover hoert unbound auch ausschliesslich fuer den Cluster auf
  # der NetBird-Adresse; die oeffentliche LAN-Adresse bleibt Host-Infrastruktur.
  nodeIPv6 = if netbirdCutover then netbird.address else "2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2";
  upstreamDNS = "2a02:21b4:8c69:6300::1"; # Mikrotik

  # IPv4-Adresse des Hosts, mit der NAT64 die Quelladresse maskiert.
  # MUSS die aktuelle Adresse von br0 sein — prüfen: `ip -4 addr show br0`.
  # Seit dem Bridge-Umzug (2026-12-04) hängt die Adresse an der br0-MAC; sie
  # ist in hosts/nixda/ethernet-gateway.nix auf eno1s MAC gepinnt, damit
  # .123 stabil bleibt. Ohne diesen Pin wandert der Lease (gesehen: .123 →
  # .115) und pool4 wird ungültig.
  # TODO Mikrotik: DHCP-Reservierung 98:e7:f4:bd:b6:a2 → 192.168.88.123
  # setzen, dann ist die Adresse auch formal garantiert.
  nat64Pool4 = "192.168.88.123";
in
{
  # --- NAT64: IPv6-Pool, aus dem IPv4-Ziele erreichbar sind (RFC 6052) ---
  # Achtung: die Option heißt `networking.jool` (nicht `services.jool`).
  networking.jool = {
    enable = true;
    nat64.default = {
      framework = "netfilter";
      global.pool6 = nat64Prefix;
      # pool4 = reservierte Transport-Adressen für die Maskierung.
      # (Leeres pool4 würde Jool automatisch mit 61001-65535 auf den globalen
      # Adressen des Hosts füllen — explizit ist hier aber besser, weil wir
      # mehr Ports bekommen: siehe ip_local_port_range unten.)
      # Die Range 40001-65535 darf sich NICHT mit dem ephemeral-Bereich
      # überschneiden, sonst: "error 22: Port range … intersects with the
      # namespace's …" (jool lehnt den Start ab).
      # https://nicmx.github.io/Jool/en/usr-flags-pool4.html#port-range
      pool4 = [
        {
          protocol = "TCP";
          prefix = "${nat64Pool4}/32";
          "port range" = "40001-65535";
        }
        {
          protocol = "UDP";
          prefix = "${nat64Pool4}/32";
          "port range" = "40001-65535";
        }
        {
          protocol = "ICMP";
          prefix = "${nat64Pool4}/32";
          "port range" = "40001-65535";
        }
      ];
    };
  };

  # --- DNS64: liefert Pods AAAA-Records für IPv4-only-Namen ---
  services.unbound = {
    enable = true;
    settings = {
      server = {
        interface = [
          "::1"
          nodeIPv6
        ];
        access-control = [
          "0.0.0.0/0 refuse"
          "::/0 refuse"
          "::1/128 allow"
          "${podCIDR} allow"
          "${lanCIDR} allow"
        ];
        # unbound erwartet die Modulliste in Anführungszeichen, der
        # NixOS-Generator schreibt Strings unverändert → Quotes mitgeben.
        "module-config" = "\"dns64 iterator\"";
        "dns64-prefix" = nat64Prefix;
        "do-not-query-localhost" = false;
        "cache-max-ttl" = 3600;
        # Kein IPv6-AAAA für ULA-lose Ziele raten — DNS64 synthetisiert nur,
        # wenn wirklich kein AAAA existiert.
        "dns64-synthall" = false;
      };
      "forward-zone" = [
        {
          name = ".";
          "forward-addr" = upstreamDNS;
        }
      ];
    };
  };

  # Keine iptables-Regeln nötig: framework = "netfilter" hakt die Instanz
  # selbst in die Kernel-Hooks. -j JOOL-Targets wären nur bei framework =
  # "iptables" erforderlich und brechen hier den firewall-Reload.

  # Startprobleme abfedern: jool darf nicht vor der Netzwerk-Konfiguration
  # anlaufen (pool4 verweist auf eine Adresse von eno1).
  systemd.services.jool-nat64-default = {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "10s";
    };
  };

  # Kollision Cilium skb->mark <-> Jool Pool4 "Mark-Trees" (Beobachtung 2026-12-29):
  # Jools Netfilter-Modul interpretiert skb->mark als Pool4-Mark-Domain (Suche nach
  # pool4 mit gleichem Mark). Unser Pool4 hat Mark 0. Lokale Pods auf nixda tragen
  # durch Cilium einen Nicht-Null-Mark (z. B. 0x0c320f00); Jool fand keine Domain
  # dazu und verwarf die Pakete mit "There is no mask domain mapped to mark ..."
  # (JSTAT_MASK_DOMAIN_NOT_FOUND) -> Timeout auf 63ff::/96 (Flux ghcr.io-OCI-Pulls,
  # JuiceFS S3, Prometheus-TSDB). Pakete ueber wg0 haben Mark 0 und liefen immer.
  # Vor Jool (Hook laeuft zwischen dstnat -100 und filter 0) setzen wir deshalb
  # ausschliesslich fuer NAT64-Ziele den Mark auf 0. Eigene, isolierte nftables-Tabelle.
  systemd.services.jool-nat64-mark-reset = {
    description = "Set skb mark 0 vor Jool NAT64 fuer pool6-Ziele (Cilium-Mark-Kollision)";
    wantedBy = [ "multi-user.target" ];
    after = [ "jool-nat64-default.service" ];
    requires = [ "jool-nat64-default.service" ];
    path = [ pkgs.nftables ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStop = "${pkgs.nftables}/bin/nft delete table ip6 jool_nat64_mark";
    };
    script = ''
      nft delete table ip6 jool_nat64_mark 2>/dev/null || true
      nft add table ip6 jool_nat64_mark
      nft 'add chain ip6 jool_nat64_mark pre { type filter hook prerouting priority -80; policy accept; }'
      nft 'add chain ip6 jool_nat64_mark out { type filter hook output priority -80; policy accept; }'
      nft add rule ip6 jool_nat64_mark pre ip6 daddr ${nat64Prefix} meta mark set 0
      nft add rule ip6 jool_nat64_mark out ip6 daddr ${nat64Prefix} meta mark set 0
    '';
  };

  # Empfehlung aus der Jool-Doku: ephemeral-Range des Hosts verkleinern,
  # damit 40001-65535 exklusiv für NAT64 frei ist. Ohne das lehnt jool den
  # Start mit error 22 ab (Default-Ephemeral ist 32768-61000).
  boot.kernel.sysctl = {
    "net.ipv4.ip_local_port_range" = "32768 40000";
    # jool braucht IPv6-Forwarding; Cilium setzt das ebenfalls, hier explizit.
    "net.ipv6.conf.all.forwarding" = lib.mkDefault 1;
  };
}
