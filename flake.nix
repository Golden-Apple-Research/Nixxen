{
  description = "Nixxen – NixOS Flake: Desktop (Hyprland), k3s-Server & -Worker";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Home Manager (Desktop-User tsathoggua)
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Hardware-Module (v. a. Raspberry Pi)
    nixos-hardware.url = "github:NixOS/nixos-hardware";

    # Secrets-Management (k3s-Token, Passwort-Hashes, SSH-Keys)
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      nixos-hardware,
      sops-nix,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;

      # Baustein für die beiden Raspberry-Pi-4-Worker
      # (unterscheiden sich nur im Hostnamen / RAM)
      mkRpi4 =
        name:
        nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          specialArgs = {
            inherit
              sops-nix
              nixos-hardware
              nixpkgs
              ;
          };
          modules = [ (./hosts + "/${name}") ];
        };
    in
    {
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-rfc-style);

      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShell {
            packages = with pkgs; [
              nixfmt-rfc-style
              sops
              age
            ];
          };
        }
      );

      # Cross-Kernel für das Xiaomi: nativ auf nixda bauen (x86_64 -> aarch64),
      # deutlich schneller als Emulation und RAM ist dort genug vorhanden:
      #   nix build .#packages.x86_64-linux.xiaomi-begonia-kernel
      packages.x86_64-linux.xiaomi-begonia-kernel =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
        in
        pkgs.pkgsCross.aarch64-multiplatform.callPackage ./modules/hardware/xiaomi-begonia/kernel-pkg.nix
          { };

      # Diagnose-ISO (IPv6/ND) mit statischer Netcup-Netzwerkkonfiguration.
      packages.x86_64-linux.netcup-iso =
        self.nixosConfigurations.netcup-diagnostics.config.system.build.isoImage;

      # Initiales qcow2-Abbild des Produktivhosts fuer den Import ueber die
      # netcup-SCP (Media -> Images -> Custom image upload). make-disk-image
      # baut GPT/ESP + ext4 mit den Labels aus hosts/netcup/default.nix und
      # installiert systemd-boot in einer kleinen QEMU-VM (braucht auf der
      # Build-Maschine /dev/kvm, sonst laeuft es nur langsam).
      packages.x86_64-linux.netcup-qcow2 =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          inherit (self.nixosConfigurations.netcup) config;
        in
        import "${nixpkgs}/nixos/lib/make-disk-image.nix" {
          inherit pkgs config;
          inherit (pkgs) lib;
          name = "netcup-qcow2";
          baseName = "nixos-netcup";
          format = "qcow2";
          # UEFI/OVMF-Layout (ESP + Root) und Bootloader-Installation im Image.
          # touchEFIVars startet die Build-VM mit OVMF, damit bootctl den
          # systemd-boot-Eintrag ohne echte NVRAM-Variable anlegen kann.
          partitionTableType = "efi";
          touchEFIVars = true;
          installBootLoader = true;
          # Nur so gross wie der Systeminhalt plus Puffer; die Root-Partition
          # waechst beim ersten Boot (boot.growPartition + autoResize).
          diskSize = "auto";
          additionalSpace = "2048M";
          # Kein nixos-Channel im Image: der Host wird ausschliesslich ueber
          # diesen Flake aktualisiert.
          copyChannel = false;
          contents = [
            {
              target = "/etc/nixos/README";
              source = pkgs.writeText "README" ''
                Dieser Host wird deklarativ aus dem Flake Nixxen verwaltet:
                   nixos-rebuild switch --flake <checkout>#netcup
                 Es gibt keine configuration.nix; Aenderungen gehoeren ins Repo.
              '';
            }
          ];
        };

      nixosConfigurations = {
        # Main Desktop: ThinkPad, AMD Ryzen 7 5700U, 16 GB, Dockingstation, Hyprland
        tsathoggua = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = {
            inherit
              sops-nix
              home-manager
              ;
          };
          modules = [ ./hosts/tsathoggua ];
        };

        # Main Server: headless, Build-Server, k3s-Server (Control Plane)
        nixda = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = { inherit sops-nix; };
          modules = [ ./hosts/nixda ];
        };

        # Externer k3s-Worker bei RackNerd (route64 + WireGuard über nixda)
        racknerd = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = { inherit sops-nix; };
          modules = [ ./hosts/racknerd ];
        };

        # Externer AMD64-VPS bei netcup (IPv6-only): k3s-Worker ueber das
        # WireGuard-Overlay, Installation per qcow2-Image (packages.netcup-qcow2).
        netcup = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = { inherit sops-nix; };
          modules = [ ./hosts/netcup ];
        };

        # Eigenstaendige Diagnose-ISO ohne common-User/Hashes und ohne K3s.
        netcup-diagnostics = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [ ./hosts/netcup/diagnostics.nix ];
        };

        # k3s-Worker: Raspberry Pi 4, 4 GB
        rpi4-4g = mkRpi4 "rpi4-4g";

        # k3s-Worker: Raspberry Pi 4, 8 GB
        rpi4-8g = mkRpi4 "rpi4-8g";

        # k3s-Worker: Xiaomi Redmi Note 8 Pro ("begonia"), USB-Ethernet an nixda.
        # Kernel/Boot via modules/hardware/xiaomi-begonia/ (pmOS Mainline-Fork)
        xiaomi-begonia = nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          specialArgs = { inherit sops-nix; };
          modules = [ ./hosts/xiaomi-begonia ];
        };
      };
    };
}
