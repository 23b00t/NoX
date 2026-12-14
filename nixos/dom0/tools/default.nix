# dom0 tools (NoX modules step 2: out of home-manager): the data of nox
# run/list/start/… and nox doctor, nox backup data, vm-gui, the rollback helpers,
# nox printers, the desktop entries for VM apps, the GitHub agent and explorer,
# all in the system profile.
{
  config,
  pkgs,
  vmRegistry,
  ...
}:
{
  imports = [
    ./vm-run.nix
    ./vm-gui.nix
    ./vm-doctor.nix
    ./privileges.nix
    ./vm-backup.nix
    ./vm-rollback.nix
    ./printers.nix
    ./desktop-entries.nix
    ./github-agent-forward.nix
    ./ssh.nix
  ];

  # `nox copy` (nox-cli src/copy.rs): the guests it may name (the nox-rpc
  # broker's)
  programs.nox.registry.copy.guests = config.services.nox-rpc.host.guests;

  # `nox fetch` shows the machine's serial number (DMI, root-only by
  # default; dom0 has the one user)
  systemd.tmpfiles.rules = [ "z /sys/class/dmi/id/product_serial 0444 - - -" ];

  environment.systemPackages = [
    # lspci: `nox fetch` names the GPUs
    pkgs.pciutils
    (import ./explorer.nix { inherit pkgs vmRegistry; })
    (import ./github-agent.nix { inherit pkgs; })
    # nox-hwcheck: hardware report (and machines/hardware.nix block, --nix)
    (pkgs.callPackage ../../../nix/nox-hwcheck.nix { })
  ];
}
