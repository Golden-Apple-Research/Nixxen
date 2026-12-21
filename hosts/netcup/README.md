# netcup: Produktivhost (k3s-Worker) per qcow2-Image

Stand: 2026-12-21.

AMD64-VPS bei netcup (4 vCPU, 8 GiB RAM, 160 GiB Storage, QEMU/KVM, UEFI-Boot).
Der Host läuft als externer k3s-Worker über das WireGuard-Overlay — analog zu
`racknerd`, nur ohne IPv4-Underlay und ohne manuelle Installation: Es gibt ein
fertiges qcow2-Abbild, das über die SCP auf die Platte importiert wird.

## Dateien

| Datei | Zweck |
|---|---|
| `default.nix` | Produktivkonfiguration (k3s-Agent, WireGuard, NetBird-Underlay, Firewall, Filesysteme) |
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

Der Host startet mit statischem IPv6, SSH nur per Key (die Keys/Hashes aus
`hosts/common`), aber **ohne** K3s-Token, **ohne** NetBird-Setup-Key und mit
einem frisch erzeugten WireGuard-Key. Der direkte Pfad Heimnetz → netcup ist
auf IP-Ebene unterbrochen (aus RackNerd erreichbar, aus dem Heimnetz 100 % Loss
auf `2a03:4000:2:2ec::/64`); wg0 läuft deshalb durch NetBird
(`modules/vpn/netbird-k3s.nix`, Design A: NetBird = Transport, k3s unverändert).

Reihenfolge (SSH nur per Sprungbrett, bis das Routing geklärt ist):

```bash
# 1. Setup-Key (aus dem Secret-Store) auf netcup ablegen -- Login-Dienst startet sonst nicht
ssh -J racknerd root@2a03:4000:2:2ec::10
sudo install -d -m 700 /var/lib/secrets/netbird
sudo sh -c 'umask 077; cat > /var/lib/secrets/netbird/setup-key'   # Key einfügen, Enter, Ctrl-D
sudo systemctl restart netbird-k3s netbird-k3s-login

# 2. NetBird-Adresse im Panel (Peers -> netcup) ablesen; ist dieselbe wie:
sudo netbird status -d | grep -E 'NetBird IP|NetBird IPv6'
# 3. WireGuard-Public-Key ermitteln (der Private Key bleibt auf dem Host)
sudo cat /etc/wireguard/wg0.key | wg pubkey
```

Den NetBird-Endpoint und den wg-Public-Key auf **nixda** eintragen
(`hosts/nixda/default.nix`, Vorlage dort auskommentiert), nixda deployen:

```bash
# Auf nixda
sudo nixos-rebuild switch --flake .#nixda
sudo wg show wg0 latest-handshakes   # netcup-Peer sollte erscheinen
sudo cat /var/lib/rancher/k3s/server/node-token
```

Node-Token auf netcup ablegen (nicht ins Git), danach startet der k3s-Agent
beim nächsten Restart von selbst:

```bash
# Auf netcup
sudo install -d -m 700 /var/lib/secrets/k3s
sudo sh -c 'umask 077; cat > /var/lib/secrets/k3s/token'   # Token einfügen, Enter, Ctrl-D
sudo systemctl restart k3s
```

```bash
# Auf nixda
sudo k3s kubectl get nodes -o wide   # netcup sollte Ready werden
```

Bis der Token liegt, startet die k3s-Unit nicht (Restart-Loop im Journal) —
das ist erwartet und harmlos. Das Gleiche gilt für `netbird-k3s-login` ohne
Setup-Key.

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
