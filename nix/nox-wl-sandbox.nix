{
  lib,
  rustPlatform,
}:
import ./crate.nix { inherit lib rustPlatform; } {
  pname = "nox-wl-sandbox";

  meta = {
    description = "Restricted Wayland socket for a VM's wprsc (security-context-v1)";
    mainProgram = "nox-wl-sandbox";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
