{
  lib,
  rustPlatform,
}:
import ./crate.nix { inherit lib rustPlatform; } {
  pname = "nox-rpc";

  meta = {
    description = "qrexec-like RPC between Xen domains, mediated by dom0 (over nox-relay)";
    mainProgram = "nox-rpc";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
