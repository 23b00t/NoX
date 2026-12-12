# ide editor: plain Helix (command `hx`), for VMs that want hx without Steel
# plugins. Its config (config.toml, languages.toml) can be pulled from a git
# remote into ~/.config/helix. Not together with steelix (same command and
# desktop entry).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  ide = config.services.ide;
  cfg = ide.helix;
in
{
  options.services.ide.helix = {
    enable = lib.mkEnableOption "Helix (plain, without Steel plugins)";

    configRepo = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "https://github.com/<you>/helix-config.git";
      description = "Git URL of the Helix config repository, synced into ~/.config/helix; null: no sync.";
    };
  };

  config = lib.mkIf (ide.enable && cfg.enable) {
    assertions = [
      {
        assertion = !ide.steelix.enable;
        message = "services.ide.helix and services.ide.steelix cannot both be enabled: both install `hx` and Helix.desktop (steelix is Helix with Steel plugins).";
      }
    ];

    services.ide.editors.helix = {
      command = "hx";
      desktop = "Helix.desktop";
    };

    environment.systemPackages = [ pkgs.helix ];

    systemd.services = lib.mkIf (cfg.configRepo != null) (
      import ./config-sync.nix {
        inherit pkgs;
        inherit (ide) user;
        name = "helix";
        repo = cfg.configRepo;
        dir = "/home/${ide.user}/.config/helix";
      }
    );
  };
}
