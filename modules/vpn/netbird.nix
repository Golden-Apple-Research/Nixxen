# NetBird-Clients direkt ueber das NixOS-Modul, ohne eigenen Optionen-Wrapper.
# Diese Datei ist noch nicht in die Hosts importiert; die Umstellung erfolgt
# erst nach Pruefung von Service-Namen und bestehendem Client-State.
{
# https://nixos.org/manual/nixos/stable/options#opt-services.netbird.clients
# https://netbird.io/knowledge-hub/using-xdp-ebpf-to-share-default-dns-port-between-resolvers
  services.netbird.clients.k3s = {
    port = 51830;
    interface = "wt0";
    autoStart = true;
    logLevel = "debug";
    openFirewall = true;
    openInternalFirewall = true;
    ui.enable = false;
    login = {
      enable = true;
      setupKeyFile = "/var/lib/secrets/netbird/setup-key";
    };
    # dns-resolver.address =
    # dns-resolver.port =
  };


}
