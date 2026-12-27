# netcup: Produktivhost (k3s-Worker) per qcow2-Image

Stand: 2026-12-21.

AMD64-VPS bei netcup (4 vCPU, 8 GiB RAM, 160 GiB Storage, QEMU/KVM, UEFI-Boot).
Der Host läuft als externer k3s-Worker direkt über das NetBird-Mesh (`wt0`) —
kein eigenes `wg0`-Overlay mehr, kein IPv4-Underlay und keine manuelle
Installation: Es gibt ein fertiges qcow2-Abbild, das über die SCP auf die
Platte importiert wird. Der k3s-Join-Token kommt per **sops-nix**.

## Dateien

| Datei | Zweck |
|---|---|
| `default.nix` | Produktivkonfiguration (k3s-Agent ueber NetBird, sops-Token, Firewall, Filesysteme) |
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

## 3. k3s-Token per sops-nix setzen (einmalig lokal)

Der Token wird aus `secrets/k3s.yaml` (Schlüssel `token`) nach
`/run/secrets/k3s-token` auf netcup entschlüsselt. Empfänger in `.sops.yaml`
sind bereits:

- dein Admin-Key (`age1t9t3...`, aus `~/.ssh/id_ed25519.pub` via `ssh-to-age`)
- netcups SSH-Host-Key (`age15tqg...`, aus `known_hosts` für `2a03:4000:2:2ec::10`)

`secrets/k3s.yaml` enthält aktuell nur einen **Platzhalter-Wert**
(`REPLACE_WITH_REAL_K3S_NODE_TOKEN`). Vor dem Deploy das echte Token aus
`/var/lib/rancher/k3s/server/node-token` auf nixda eintragen:

```bash
# Einmalig Age-Key fuer sops aus dem eigenen SSH-Key erzeugen:
mkdir -p ~/.config/sops/age
nix run nixpkgs#ssh-to-age -- -private-key -i ~/.ssh/id_ed25519 \
  > ~/.config/sops/age/keys.txt
chmod 600 ~/.config/sops/age/keys.txt

cd Nixxen
nix run nixpkgs#sops -- secrets/k3s.yaml   # token: durch echtes Token ersetzen
git add secrets/k3s.yaml
```

Hinweise:
- `ssh-to-age` fragt ggf. die Passphrase von `~/.ssh/id_ed25519` ab. Alternativ
  kannst du einen eigenen `age`-Key (`age-keygen`) nutzen und dessen Public Key
  stattdessen in `.sops.yaml` eintragen.
- Falls netcup einmal **neu installiert** wird (neue SSH-Host-Keys), stimmt der
  Host-Key-Recipient nicht mehr → neuen Host-Key per `ssh-to-age` ermitteln,
  in `.sops.yaml` tauschen und `sops updatekeys secrets/k3s.yaml` laufen lassen.
- Weitere Worker umstellen: `services.nixxen.sopsK3sToken.enable = true` am Host
  setzen, dessen Age-Public-Key in `.sops.yaml` ergänzen und
  `sops updatekeys secrets/k3s.yaml` ausführen. Ohne diese Option bleiben sie
  bei `/var/lib/secrets/k3s/token` (Opt-in).

## 4. NetBird-Adresse von nixda & Deploy

Der direkte Pfad Heimnetz ↔ netcup ist auf IP-Ebene unterbrochen; `k3s` laeuft
deshalb direkt ueber NetBird (`wt0`):

1. Auf **nixda** `services.nixxen.netbird.address` auf nixdas NetBird-IPv6 setzen
   (`ip -6 addr show dev wt0` auf nixda) und nixda deployen. Dadurch kommt
   `--tls-san=<nixdas-NetBird-IPv6>` automatisch in den k3s-Server (siehe
   `modules/k3s/server.nix`); CIDRs und `k3sNode` bleiben dabei unveraendert.
   Auf nixda ist `k3s.restartIfChanged = false` (und
   `systemd-networkd.restartIfChanged = false`): Nach dem Switch einmalig
   `systemctl restart k3s` ausfuehren (oder Reboot), sonst laeuft der API-Server
   ohne den neuen SAN weiter. Kurzer API-Aussetzer dabei, laufende Pods bleiben.
2. Auf **netcup** `services.nixxen.netbird.controlPlaneAddress` auf dieselbe
   NetBird-IPv6 von nixda setzen (oder in einem gemeinsamen Modul pflegen).
   Erst dann zeigt `serverAddr` auf `https://[<nixda-netbird-ip>]:6443` und die
   NixOS-Warning verschwindet.
3. NetBird-ACL pruefen: Die Policy `k3s-node-mesh` muss zwischen Peers der
   Gruppe `k3s-nodes` **TCP 6443** (kube-apiserver auf nixda) erlauben — nixda
   muss dafür selbst in `k3s-nodes` sein. `wt0` ist in der NixOS-Firewall bereits
   ein `trustedInterface`.

Auf netcup vor dem Switch liegt die manuell gesetzte Datei
`/var/lib/secrets/k3s/token` bereits vor; nach dem Switch auf sops wird sie von
k3s nicht mehr gelesen (liegt ungenutzt herum und kann dann weg).

Der k3s-nodes-Setup-Key fuer NetBird selbst (falls der Peer neu angemeldet
werden muss) bleibt weiterhin `/var/lib/secrets/netbird/setup-key`:

```bash
ssh netcup-1   # laut ~/.ssh/config via ProxyJump racknerd
install -d -m 700 /var/lib/secrets/netbird
umask 077
$EDITOR /var/lib/secrets/netbird/setup-key
chmod 600 /var/lib/secrets/netbird/setup-key
nixos-rebuild switch --flake '<checkout>#netcup'
systemctl status netbird netbird-login k3s --no-pager
netbird status -d
```

Fuer die spaetere ULA-/CIDR-Migration gilt weiterhin
`notes/summaries/netbird-k3s-migration.md` — die CIDRs aendern sich hier noch
nicht.

## Netzwerk

```text
Interface:                  ens3
Öffentliche Hostadresse:    2a03:4000:2:2ec::10/64
Eigene Link-local:          fe80::b885:4aff:fe1c:cb7c/10
Gateway (SCP):              fe80::1
DNS:                        2606:4700:4700::1111
                            2001:4860:4860::8888
NetBird (wt0):              fd7b:a4f0:71c6:c2f6:c156:1ee2:377b:fa2e
k3s node-ip:                NetBird-IPv6 von netcup (s. o.)
k3s serverAddr:             https://[<nixda-NetBird-IPv6>]:6443
```

- Kein `wg0` mehr auf netcup (Peer-Block auf nixda ist ebenfalls entfernt; `wg0`
  auf nixda/racknerd bleibt bestehen, bis dort umgestellt wird).
- Kein IPv4 konfiguriert: Der Host selbst ist Single-Stack IPv6. **Achtung
  Pod-Egress ohne wg0:** Die NAT64-Adressen (`2a02:21b4:8c69:63ff::/96`) liegen
  nicht im NetBird-Overlay — über `wg0` waren sie vorher erreichbar, direkt über
  `wt0` gibt es dafür ohne eigene Route/NetBird-Network-Route keinen Pfad.
  Ebenso ist offenes Cilium-`routingMode: native` (Pod-IPs statt Node-IPs im
  aeusseren Paket) ueber `wt0` nur moeglich, wenn die Pod-CIDRs in NetBird als
  Routes/AllowedIPs ankommen. Das gehoert zum Phase-2-Design, bevor netcup
  produktiv Cluster-Traffic bedient.

## Firewall

Öffentlich nur SSH (TCP 22) und NetBird P2P (UDP 51830). Kubelet (10250),
Cilium Health (4240) und Hubble Peer (4244) sind auf `ens3` nicht offen — der
Verkehr laeuft ueber `wt0`, das als `trustedInterface` freigegeben ist. Die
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
