{ lib, pkgs, ... }:

{
  imports = [
    ../common
    ./hardware-configuration.nix
    ../../modules/k3s/agent.nix
    ../../modules/vpn/netbird-node.nix
    ../../modules/vpn/wireguard.nix
  ];

  networking.hostName = "racknerd";

  # Phase 1: Mesh-Onboarding, bisherige k3s-Adressen/CIDRs bleiben aktiv.
  services.nixxen.netbird.enable = true;
  services.nixxen.netbird.address = "fd7b:a4f0:71c6:c2f6:ea52:4600:6877:645d";  # nach dem Peer-Join aus dem Panel
  # services.nixxen.netbird.controlPlaneAddress = "fd7b:a4f0:71c6:c2f6:fc17:3362:3603:a2a6";  # NetBird-IPv6 von nixda
  # services.nixxen.netbird.k3sNode = true; # erst fuer den Phase-2-Cutover

  networking.useNetworkd = true;
  networking.useDHCP = false;

  networking.interfaces.ens3.ipv4.addresses = [
    {
      address = "23.94.101.184";
      prefixLength = 24;
    }
  ];
  networking.defaultGateway = {
    address = "23.94.101.1";
    interface = "ens3";
  };
  networking.nameservers = [
    "1.1.1.1"
    "8.8.8.8"
  ];

  boot.loader.grub.ipxe."netboot-xyz" = ''
    #!ipxe
    ifopen net0
    set net0/ip 23.94.101.184
    set net0/netmask 255.255.255.0
    set net0/gateway 23.94.101.1
    set dns 1.1.1.1
    chain --autofree https://boot.netboot.xyz
  '';

  users.users.root.openssh.authorizedKeys.keys = [
    "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIE0eEEBd//xMxb9O3662lYYnKN2o8Q4BJh0NSbMVoSfIAAAACHNzaDpyb290 root@tsathoggua"
  ];

  # Die Private Keys liegen als reine Schlüsseldateien unter /etc/wireguard
  # und werden bewusst nicht in Git/Nix-Store kopiert.
  networking.wireguard.interfaces = {
    route64 = {
      ips = [ "2a11:6c7:f04:2ac::2/64" ];
      privateKeyFile = "/etc/wireguard/route64.key";
      peers = [
        {
          publicKey = "Ev69yelo7o5JrY376N9Ltd14+BR07Tb1wdePFgDOP3A=";
          allowedIPs = [
            "::/1"
            "8000::/1"
          ];
          endpoint = "118.91.187.67:20130";
          persistentKeepalive = 15;
        }
      ];
    };

    mikrotik = {
      ips = [ "2a11:6c7:1202:ac01::1/64" ];
      listenPort = 51821;
      privateKeyFile = "/etc/wireguard/mikrotik.key";
      peers = [
        {
          publicKey = "7wNMCkzJ+yi0Aho96MCfkRqwnSU1euX+lRpxsTlvHlk=";
          allowedIPs = [
            "2a11:6c7:1202:ac01::2/128"
            "2a11:6c7:1202:ac00::/56"
          ];
          persistentKeepalive = 30;
        }
      ];
    };
  };

  services.nixxen.wireguard = {
    enable = true;
    role = "client";
    address = "fd42:7::4/64";
    endpoint = null;
    serverPublicKey = "1WNZ3ny64CRPKEoXmoxM9Y2M7d83KzeCPf9HkrHMAyw=";
    allowedIPs = [
      "fd42:7::/64"
      "2a02:21b4:8c69:6300::/56"

      "::/0"
    ];
  };

  systemd.services.racknerd-pod-egress = {
    description = "Policy-Routing: Pod-IPv6-Egress über wg0 zu nixda";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-networkd.service" ];
    partOf = [ "systemd-networkd.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      ${pkgs.iproute2}/bin/ip -6 rule add pref 100 from 2a02:21b4:8c69:6300::/56 to 2a02:21b4:8c69:6300::/56 lookup main 2>/dev/null || true
      ${pkgs.iproute2}/bin/ip -6 rule add pref 200 from 2a02:21b4:8c69:6300::/56 lookup 100 2>/dev/null || true
      ${pkgs.iproute2}/bin/ip -6 route replace default dev wg0 table 100
    '';
  };

  services.k3s = {
    serverAddr = lib.mkForce "https://[fd42:7::1]:6443";

    nodeIP = lib.mkForce "fd42:7::4";
    nodeLabel = lib.mkForce [
      "topology.kubernetes.io/zone=wan"
      "homelab.0x84.ch/network=wan"
    ];
    extraKubeletConfig = {

      systemReserved.memory = "128Mi";
      evictionHard."memory.available" = "100Mi";
    };
  };

  networking.firewall.allowedTCPPorts = lib.mkForce [ 22 ];
  networking.firewall.interfaces = {
    wg0.allowedTCPPorts = [
      10250
      4240
      4244
    ];
    mikrotik.allowedTCPPorts = [
      10250
      4240
      4244
    ];
    "lxc+".allowedTCPPorts = [
      10250
      4240
    ];
  };
}
