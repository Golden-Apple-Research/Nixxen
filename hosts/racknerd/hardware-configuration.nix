# RackNerd KVM, BIOS-Boot auf /dev/vda. Bestehende Partitionierung:
# vda1 = BIOS-BOOT, vda2 = ext4 root, vda3 = swap.
{ modulesPath, ... }:

{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  boot.initrd.availableKernelModules = [
    "ata_piix"
    "uhci_hcd"
    "virtio_pci"
    "virtio_scsi"
    "sd_mod"
    "sr_mod"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ ];
  boot.extraModulePackages = [ ];

  boot.loader.grub = {
    enable = true;
    device = "/dev/vda";
  };

  fileSystems."/" = {
    device = "/dev/vda2";
    fsType = "ext4";
  };

  # swapDevices = [ { device = "/dev/vda3"; } ];
}
