{ pkgs, vmRegistry, ... }:
let
  quoted =
    feature:
    builtins.concatStringsSep " " (map (vm: "\"${vm.name}\"") (vmRegistry.vmHasFeature feature));
in
pkgs.writeShellScriptBin "explorer" ''
  #!/usr/bin/env bash
  set -euo pipefail

  # VMs by file manager ("explorer-<manager>" features)
  yazi_vms=(${quoted "explorer-yazi"})
  thunar_vms=(${quoted "explorer-thunar"})

  # Populate rofi with them
  selected=$(printf '%s\n' "''${yazi_vms[@]}" "''${thunar_vms[@]}" | sort | rofi -dmenu -i -p "Start VM" -theme /etc/xdg/rofi/config.rasi)

  # If a selection was made, start the corresponding VM and open its file manager
  [ -n "$selected" ] || exit 0
  for vm in "''${thunar_vms[@]}"; do
    # Thunar's launcher (thunar.nix) gives it a session bus of its own
    if [ "$vm" = "$selected" ]; then exec nox run "$selected" thunar; fi
  done
  # foot in the VM over wprs (image previews stay in the VM)
  exec nox run "$selected" foot yazi
''
