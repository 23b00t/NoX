# One crate of the Cargo workspace as a package. Its source holds the
# workspace manifest and lock, every member's Cargo.toml and only the trees
# of `crates`, so a change in another crate leaves this package (and every
# VM image that contains it) alone.
{ lib, rustPlatform }:
{
  pname,
  # Crate directories under crates/: the package and its path dependencies
  crates ? [ pname ],
  ...
}@args:
let
  members = (lib.importTOML ../Cargo.toml).workspace.members;
  stubbed = lib.filter (m: !lib.elem (baseNameOf m) crates) members;
in
rustPlatform.buildRustPackage (
  removeAttrs args [ "crates" ]
  // {
    version = "0.1.0";
    src = lib.fileset.toSource {
      root = ../.;
      fileset = lib.fileset.unions (
        [
          ../Cargo.toml
          ../Cargo.lock
        ]
        ++ map (m: ../. + "/${m}/Cargo.toml") members
        ++ map (c: ../crates + "/${c}") crates
      );
    };
    # Cargo loads every member of the workspace: the left-out ones get
    # empty targets (never built, `-p` selects the package)
    postPatch = ''
      for m in ${lib.escapeShellArgs stubbed}; do
        mkdir -p "$m/src"
        touch "$m/src/lib.rs" "$m/src/main.rs"
      done
    ''
    + args.postPatch or "";
    cargoLock.lockFile = ../Cargo.lock;
    cargoBuildFlags = [
      "-p"
      pname
    ];
    cargoTestFlags = [
      "-p"
      pname
    ];
  }
)
