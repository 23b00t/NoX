{ lib, rustPlatform }:
import ./crate.nix { inherit lib rustPlatform; } {
  pname = "nox-bus-bridge";

  meta = {
    description = "Notifications and tray between a VM's session bus and dom0's filtered bus";
    mainProgram = "nox-bus-bridge";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
