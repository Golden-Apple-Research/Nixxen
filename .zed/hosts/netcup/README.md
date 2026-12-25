# netcup: Produktivhost (k3s-Worker) per qcow2-Image

Stand: 2026-12-21.

AMD64-VPS bei netcup (4 vCPU, 8 GiB RAM, 160 GiB Storage, QEMU/KVM, UEFI-Boot).
Der Host läuft als externer k3s-Worker über das WireGuard-Overlay — analog zu
`racknerd`, nur ohne IPv4-Underlay und ohne manuelle Installation: Es gibt ein
fertiges qcow2-Abbild, das über die SCP auf die Platte importiert wird.

## Dateien

| Datei | Zweck |
|---|---|
| `default.nix` | Produktivkonfiguration (k3s-Agent, WireGuard, Firewall, Filesysteme) |
| `network.nix` | Statische IPv6-Konfiguration von `ens3` (ISO und Host) |
| `diagnostics.nix` | Eigenständige Diagnose-ISO (importiert `default.nix` nicht) |
| `tools.nix` | Netzwerk-Diagnosesuite, nur in der Diagnose-ISO |

## 1. Image bauen

```bash
cd Nixxen
nix build .#netcup-qcow2 --out-link result-netcup-qcow2
ls -lh result-netcup-qcow2/
#   nixos-netcup.qcow2   <- dieses Abbild hochladen
#   efi-vars.fd          <- NVRAM-Stub aus der Build-VM, nicht noetig
```

Das Abbild enthält den kompletten System-Closure (Kernel, k3s, Cilium-Abhängigkeiten
sind nicht enthalten — die kommen als Pods). Es ist bewusst klein (Systeminhalt +
2 GiB Puffer); die Root-Partition wächst beim ersten Boot auf die volle Platte
(`boot.growPartition` + `fileSystems."/".autoResize`).

Der Build läuft in einer kleinen QEMU-VM (`make-disk-image.nix`) und installiert
dort systemd-boot in die ESP. Auf der Build-Maschine beschleunigt `/dev/kvm`
das deutlich; ohne KVM läuft es, dauert aber deutlich länger.

## 2. Image in netcup importieren

1. SCP → **Media → Images → Custom image upload**: `nixos-netcup.qcow2` hochladen
   (unterstützt werden `.qcow`, `.qcow2`, `.raw`).
2. Servereinstellungen: **UEFI-Boot aktivieren** (netcup stellt Neuinstallationen
   ohnehin auf UEFI um; das Image hat nur einen EFI-Bootloader, kein BIOS-GRUB).
3. Unter **Images** das hochgeladene Abbild auswählen und auf die Platte
   importieren. Achtung: das löscht den bisherigen Inhalt der VM-Platte.
4. VM starten, in der SCP-Konsole den Boot beobachten (systemd-boot →
   NixOS-Default-Eintrag).

## 3. Nach dem ersten Boot

Der Host startet mit statischem IPv6, SSH nur per Key und ohne K3s-Token.
Der direkte Pfad Heimnetz → netcup ist auf IP-Ebene unterbrochen; NetBird ist
das unabhaengige Mesh-Underlay. Der bereits manuell onboardete Default-Client
wird beim naechsten Deploy von `modules/vpn/netbird-node.nix` als **derselbe**
`netbird.service` uebernommen — kein zweiter Daemon und kein neuer State.

Vor dem Deploy den k3s-nodes-Setup-Key aus dem Secret-Store ablegen:

```bash
ssh -J racknerd root@2a03:4000:2:2ec::10
install -d -m 700 /var/lib/secrets/netbird
umask 077
$EDITOR /var/lib/secrets/netbird/setup-key
chmod 600 /var/lib/secrets/netbird/setup-key
nixos-rebuild switch --flake 'path:.#netcup'
systemctl status netbird netbird-login --no-pager
netbird status -d
```

Fuer die weitere Migration (NetBird-Adresse eintragen, ULA-Cutover, neues
Node-Token) gilt `notes/summaries/netbird-k3s-migration.md`. Der alte
wg0-Abschnitt bleibt bis zum erfolgreichen Phase-2-Cutover aktiv.

## Netzwerk

```text
Interface:                  ens3
Öffentliche Hostadresse:    2a03:4000:2:2ec::10/64
Provider-Link-local:        fe80::b885:4aff:fe1c:cb7c/10
Gateway (SCP):              fe80::1
DNS:                        2606:4700:4700::1111
                            2001:4860:4860::8888
Overlay (wg0):              fd42:7::5/64   (nixda fd42:7::1, racknerd fd42:7::4)
k3s node-ip:                fd42:7::5
```

- Kein IPv4 konfiguriert: Der Cluster ist Single-Stack IPv6, IPv4-only-Ziele
  aus den Pods laufen über das NAT64/DNS64 auf nixda (`63ff::/96` liegt im
  Heimat-/56, das über `wg0` geroutet wird). Für IPv4-only-Ziele auf dem Host
  selbst (z. B. eine Registry) bräuchte es IPv4 auf `ens3`.
- Kein K3s-Pod- oder Service-CIDR wird aus dem öffentlichen `/64` abgeleitet.
- `network.nix` ist die während der IPv6-Diagnose festgelegte statische Baseline
  (networkd, `IPv6AcceptRA=false`). Sobald die Uplink-Frage geklärt ist, kann
  sie für den Host auf RA umgestellt werden, ohne den k3s-Teil anzufassen.

## Firewall

Öffentlich nur SSH (TCP 22) und WireGuard (UDP 51820). Kubelet (10250), Cilium
Health (4240) und Hubble Peer (4244) sind nur über `wg0` freigegeben. Die
Cilium-spezifischen Ausnahmen (`cilium_host`/`cilium_net`, `lxc+`, rpfilter)
kommen aus `modules/k3s/agent.nix`.

## Diagnose-ISO

Für Netzwerkdiagnose (IPv6-Paketverlust, Neighbor Discovery) gibt es weiterhin
die eigenständige ISO ohne `hosts/common` und ohne k3s:

```bash
nix build .#netcup-iso --out-link result-netcup-iso
```

Die ISO wird in der SCP unter **Media → DVD Drive → Custom ISO upload** hochgeladen
und mit aktivem *Boot from CD-ROM* gestartet. Details zum Werkzeugumfang
(`netcup-net-report`, `netcup-net-test`) stehen in `tools.nix` bzw. in der
ISO unter `/etc/netcup-diagnose/README`.
