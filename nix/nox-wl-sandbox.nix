{
  lib,
  rustPlatform,
}:
rustPlatform.buildRustPackage {
  pname = "nox-wl-sandbox";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../Cargo.toml
      ../Cargo.lock
      ../crates
    ];
  };
  cargoLock.lockFile = ../Cargo.lock;
  cargoBuildFlags = [
    "-p"
    "nox-wl-sandbox"
  ];
  cargoTestFlags = [
    "-p"
    "nox-wl-sandbox"
  ];

  meta = {
    description = "Restricted Wayland socket for a VM's wprsc (security-context-v1)";
    mainProgram = "nox-wl-sandbox";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
