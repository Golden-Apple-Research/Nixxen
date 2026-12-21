# Diagnose-Suite fuer IPv6, VirtIO/E1000, Neighbor Discovery und TCP/TLS.
{ pkgs, ... }:
let
  netcupReport = pkgs.writeShellScriptBin "netcup-net-report" ''
    set -u
    section() { printf '\n===== %s =====\n' "$1"; }

    section "Zeit und System"
    date -u
    uname -a

    section "Interface und Treiber"
    ip -br link
    ethtool -i ens3 || true

    section "IPv6-Adressen"
    ip -br -6 addr show dev ens3

    section "Policy-Routing und Default-Routen"
    ip -6 rule show
    ip -6 route show table main | grep -E '^(default|2a03:|fe80:)' || true
    ip -6 route get 2606:4700:4700::1111 || true

    section "IPv6-Neighbor-Cache"
    ip -6 neigh show dev ens3

    section "Interface-Zaehler"
    ethtool -S ens3 || true
    ip -s link show dev ens3

    section "Resolver"
    cat /etc/resolv.conf
    getent ahosts cache.nixos.org || true

    section "Hinweis"
    echo "DNS/Firewall/Fehler sind keine ausreichenden Belege ohne gekoppelten TCP-/ND-Mitschnitt."
  '';

  netcupTest = pkgs.writeShellScriptBin "netcup-net-test" ''
    set -u
    target="''${1:-https://cache.nixos.org/nix-cache-info}"
    echo "Fuenf individuelle HTTPS-Tests gegen $target (kein Retry)."
    for attempt in 1 2 3 4 5; do
      curl -6 --silent --show-error --output /dev/null \
        --connect-timeout 4 --max-time 8 \
        --write-out "Versuch %{exitcode}: HTTP %{http_code}, connect %{time_connect}s, total %{time_total}s\n" \
        "$target"
      sleep 1
    done
  '';
in
{
  environment.systemPackages = with pkgs; [
    # Ethernet / IPv4+IPv6 / Neighbor Discovery
    tcpdump
    ndisc6
    iproute2
    iputils
    ethtool
    mtr
    traceroute

    # DNS / TCP / TLS
    dnsutils
    curl
    socat
    openssl

    # Zusaetzliche aktive Tests nur gegen eigene bzw. erlaubte Ziele.
    nmap
    iperf3

    # System- und Socket-Diagnose sowie allgemeine Arbeitswerkzeuge.
    conntrack-tools
    lsof
    pciutils
    sysstat
    jq
    btop
    htop
    tmux
    vim
    ripgrep

    netcupReport
    netcupTest
  ];

  environment.etc."netcup-diagnose/README".text = ''
    Netcup IPv6-Diagnose
    ====================

    netcup-net-report
        Adressen, Treiber, Routen, Neighbor-Cache, Zaehler und Resolver anzeigen.

    netcup-net-test [URL]
        Fuenf individuelle HTTPS-Verbindungen mit TLS-Pruefung ausfuehren.
        Standard: https://cache.nixos.org/nix-cache-info

    rdisc6 -1 ens3
        Router Advertisements auf dem eigenen Uplink beobachten/anfordern.

    tcpdump -eni ens3 'icmp6 or (ip6 and tcp port 443)'
        ND und TCP beobachten. Dieser Filter enthaelt auch ND-Rauschen anderer
        Hosts. Immer zeitlich mit genau einem Testverkehr abgleichen.

    ndisc6 2a03:4000:2:2ec::10 ens3
        Beispiel fuer eine ND-Abfrage. Nur eigene/erlaubte Adressen abfragen,
        keine fremden Adressen oder uebergeordneten Providerbereiche scannen.

    mtr -6 --tcp --port 443 <Ziel>
        TCP-MTR, sofern das Ziel den jeweiligen Port erreicht.

    Keine FreeBSD-sysctls, Provider-Routeradressen oder ND-Seeding-Skripte aus
    fremden Beispielen uebernehmen. Router/IP/MAC jedes Falls selbst erfassen.
  '';
}
