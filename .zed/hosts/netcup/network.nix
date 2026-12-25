# Statische Netcup-Netzwerkkonfiguration, gemeinsam fuer Diagnose-ISO und Host.
{ lib, ... }:
{
  networking.useNetworkd = true;
  networking.useDHCP = false;

  # Die NixOS-Installations-ISO aktiviert NetworkManager; fuer unseren
  # statischen Test lassen wir networkd die Konfiguration vollstaendig
  # verwalten, damit RA- und manuelle Gateways nicht gemischt werden.
  networking.networkmanager.enable = lib.mkForce false;

  networking.interfaces.ens3 = {
    useDHCP = false;
    ipv6.addresses = [
      {
        # Frei gewaehlte Hostadresse innerhalb des zugewiesenen /64.
        address = "2a03:4000:2:2ec::10";
        prefixLength = 64;
      }
      {
        # Wird im Netcup-SCP zur VM-MAC angezeigt. Link-local ist eine
        # separate Adresse; daraus wird KEIN K3s-/Pod-Adressbereich.
        address = "fe80::b885:4aff:fe1c:cb7c";
        prefixLength = 10;
      }
    ];
  };

  networking.defaultGateway6 = {
    address = "fe80::1"; # laut SCP Network -> Gateway / Routed to
    interface = "ens3";
  };

  networking.nameservers = [
    "2606:4700:4700::1111"
    "2001:4860:4860::8888"
  ];
  services.resolved.enable = true;

  # Keine RA-Default-Multipath-Routen in dieser Konfiguration. Damit pruefen
  # wir zunaechst den statisch durch Netcup vorgegebenen Weg ueber fe80::1.
  systemd.network.networks."40-ens3".networkConfig.IPv6AcceptRA = false;

  # Ein defekter Uplink darf die Konsole/Diagnose nicht beim Boot blockieren.
  systemd.network.wait-online.enable = false;
}
