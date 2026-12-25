# NixOS-26.11-Installations-/Diagnose-ISO fuer den netcup-VPS.
# Kein Import von hosts/common: Es sollen keine hostuebergreifenden Hashes,
# Nutzer, Domains oder kuenftigen K3s-Secrets in dieses oeffentlich hochladbare
# Installationsabbild einfliessen.
{ modulesPath, pkgs, ... }:
{
  imports = [
    "${modulesPath}/installer/cd-dvd/installation-cd-minimal.nix"
    "${modulesPath}/profiles/qemu-guest.nix"
    ./network.nix
    ./tools.nix
  ];

  nixpkgs.hostPlatform = "x86_64-linux";
  networking.hostName = "netcup-diagnostics";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Wichtig: Zielsysteme werden aus Nixxen/flake.lock (nixos-26.11)
    # installiert, unabhaengig von der Release der Live-Umgebung.
    auto-optimise-store = true;
  };

  services.qemuGuest.enable = true;
  services.openssh = {
    enable = true;
    openFirewall = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
  };

  # Public Key aus der bestehenden RackNerd-Konfiguration; kein Private Key.
  users.users.root.openssh.authorizedKeys.keys = [
    "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIE0eEEBd//xMxb9O3662lYYnKN2o8Q4BJh0NSbMVoSfIAAAACHNzaDpyb290 root@tsathoggua"
  ];

  # UEFI fuer Netcups QEMU/OVMF; die ISO ist zusaetzlich USB-bootfaehig.
  # Vollstaendiger Dateiname; baseName setzt das ISO-Modul selbst fest.
  image.fileName = "nixos-netcup-diagnostics.iso";
  isoImage.makeEfiBootable = true;
  isoImage.makeUsbBootable = true;

  environment.systemPackages = with pkgs; [
    parted
    gptfdisk
    dosfstools
    e2fsprogs
    git
  ];

  system.stateVersion = "26.11";
}
