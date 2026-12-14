{
  lib,
  rustPlatform,
  vchan-libs,
}:
import ./crate.nix { inherit lib rustPlatform; } {
  pname = "nox-relay";
  buildInputs = [ vchan-libs ];

  meta = {
    description = "Relays Unix sockets between Xen domains over one vchan";
    mainProgram = "nox-relay";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
