{
  lib,
  rustPlatform,
  installShellFiles,
}:
(import ./crate.nix { inherit lib rustPlatform; } {
  pname = "nox-cli";
  crates = [
    "nox-cli"
    "nox-api"
  ];
  nativeBuildInputs = [ installShellFiles ];
  postInstall = ''
    installShellCompletion --bash --name nox crates/nox-cli/completions/nox.bash
  '';

  meta = {
    description = "One command for the NoX tools in dom0";
    mainProgram = "nox";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}).overrideAttrs
  (old: {
    # crate.nix tests only the package itself; nox-api holds the JSON contract
    cargoTestFlags = old.cargoTestFlags ++ [
      "-p"
      "nox-api"
    ];
  })
