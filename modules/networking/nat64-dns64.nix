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
  lib,
  ...
}:

let
  # Netzplan aus dem ISP-/56 2a02:21b4:8c69:6300::/56
  lanCIDR = "2a02:21b4:8c69:6300::/64";
  podCIDR = "2a02:21b4:8c69:6304::/62";
  nat64Prefix = "2a02:21b4:8c69:63ff::/96";
  nodeIPv6 = "2a02:21b4:8c69:6300:9ae7:f4ff:febd:b6a2";
  upstreamDNS = "2a02:21b4:8c69:6300::1"; # Mikrotik

  # IPv4-Adresse des Hosts, mit der NAT64 die Quelladresse maskiert.
  # MUSS die aktuelle Adresse von eno1 sein — prüfen: `ip -4 addr show eno1`.
  # 2026-11-17: 192.168.88.123 (früher .117 — DHCP-Lease hatte gewechselt,
  # genau dadurch wird pool4 ungültig).
  # TODO Mikrotik: statisches DHCP-Lease für nixda auf .123 setzen, sonst
  # bricht NAT64 beim nächsten Lease-Wechsel erneut.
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

  # Das NixOS-Modul erstellt NUR die jool-Instanz — es hängt sie NICHT in den
  # Paketfluss. Beim Netfilter-Framework braucht jool dafür iptables-Targets
  # im mangle-PREROUTING (extraCommands, weil die Firewall iptables-nft nutzt).
  # Ohne diese beiden Regeln lief DNS64 korrekt (63ff::…), aber jeder Connect
  # in einen Timeout: die Pakete erreichten jool schlicht nie (2026-11-27).
  # IPv6: alles aus dem DNS64-Präfix an die Instanz übergeben.
  # IPv4: Rückverkehr an die pool4-Adresse ebenfalls durch die Instanz.
  networking.firewall.extraCommands = ''
    ip6tables -t mangle -A PREROUTING -d ${nat64Prefix} -j JOOL --instance default
    iptables  -t mangle -A PREROUTING -d ${nat64Pool4} -j JOOL --instance default
  '';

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

  # Empfehlung aus der Jool-Doku: ephemeral-Range des Hosts verkleinern,
  # damit 40001-65535 exklusiv für NAT64 frei ist. Ohne das lehnt jool den
  # Start mit error 22 ab (Default-Ephemeral ist 32768-61000).
  boot.kernel.sysctl = {
    "net.ipv4.ip_local_port_range" = "32768 40000";
    # jool braucht IPv6-Forwarding; Cilium setzt das ebenfalls, hier explizit.
    "net.ipv6.conf.all.forwarding" = lib.mkDefault 1;
  };
}
