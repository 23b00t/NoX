# `nox lab attach|detach <vm>`, `nox lab list` (crates/nox-cli/src/lab.rs):
# hangs a labTarget VM (registry) on sys-firewall's lab bridge vm-lab while
# kali tests its apps, and takes it off again. Only registry labTarget VMs;
# the vif is not persistent (gone after a restart of the VM or sys-firewall,
# attach again). Guest side: vms/modules/lab-target.nix, bridge and filter:
# vms/sys-firewall. The targets are section `lab` of /etc/nox/registry.json.
{
  lib,
  config,
  vmRegistry,
  ...
}:
let
  cfg = config.services.xen-lab;

  targets = builtins.filter (vm: vm.labTarget or false) vmRegistry.vms;
  octet = vm: lib.toInt (lib.last (lib.splitString "." vm.ip));
  mac = vm: (import ../registry/macs.nix { inherit lib; }).lab (octet vm);
in
{
  options.services.xen-lab.enable = lib.mkEnableOption "the `nox lab` command (kali lab bridge in sys-firewall)";

  config = lib.mkIf cfg.enable {
    programs.nox.registry.lab = map (vm: {
      inherit (vm) name;
      short = vm.short or vm.name;
      mac = mac vm;
      address = "10.5.0.${toString (octet vm)}";
    }) targets;
  };
}
