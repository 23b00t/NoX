# Type of nox.theme (registry, the fleet), nox.desktop.theme (dom0) and
# services.niri-vm.theme (VMs with their own niri): which theme
# (desktop/themes/<name>.nix), single color overrides, and the look of the
# generated wallpaper and lock screen (nix/nox-branding.nix, templates from
# branding/gen.py).
{ lib }:
let
  inherit (lib) mkOption types;

  # "rrggbb" without '#' (a '#' would end up doubled in CSS and KDL)
  hex = types.strMatching "[0-9a-fA-F]{6}";

  # flavor, shade and decor; with a parent (the lock screen) they default to
  # the parent's values, except those set in `own`
  look =
    parent: own:
    let
      option =
        name: default: type: description:
        let
          inherits = parent != null && !(own ? ${name});
        in
        mkOption {
          inherit type description;
          default = own.${name} or (if parent == null then default else parent.${name});
        }
        // lib.optionalAttrs inherits {
          defaultText = lib.literalExpression "theme.${name}";
        };
    in
    {
      flavor = option "flavor" "organic" (types.enum [
        "organic"
        "neon"
        "glitch"
      ]) "Logo style: organic (glossy 3D), neon (glowing tubes) or glitch.";
      shade =
        option "shade" "dark"
          (types.enum [
            "normal"
            "dark"
          ])
          "Background of the graphics: the theme's colors (normal) or pulled 45 % towards black (dark). The desktop colors stay as they are.";
      decor =
        option "decor"
          [
            "moon"
            "stars"
          ]
          (types.listOf (
            types.enum [
              "moon"
              "stars"
            ]
          ))
          "Sky behind the logo: a crescent moon, stars, both or none.";
    };
in
types.submodule (
  { config, ... }:
  {
    options = look null { } // {
      name = mkOption {
        type = types.enum (map (lib.removeSuffix ".nix") (builtins.attrNames (builtins.readDir ./themes)));
        default = "nox";
        description = "Theme (desktop/themes/<name>.nix): colors for niri, waybar, rofi, mako, swaylock, foot, GTK/Qt, logo and wallpaper; icon theme.";
      };
      dark = mkOption {
        type = types.bool;
        default = true;
        description = "GTK and Qt apps in their dark variant (dom0 and the VMs: GTK theme, color-scheme, Qt style). false = the light variant; the desktop's own colors come from the theme.";
      };
      cursor = {
        name = mkOption {
          type = types.str;
          default = "Bibata-Modern-Ice";
          description = "Cursor theme (XCursor) of niri, GTK/Qt apps in dom0 and the VMs' apps over wprs.";
        };
        size = mkOption {
          type = types.ints.positive;
          default = 24;
          description = "Cursor size in px.";
        };
        package = mkOption {
          type = types.str;
          default = "bibata-cursors";
          example = "adwaita-icon-theme";
          description = "Attribute name in pkgs of the package with the cursor theme (a name: the fleet's theme is evaluated without pkgs). Installed in dom0 and every VM.";
        };
      };
      font = {
        family = mkOption {
          type = types.str;
          default = "FiraCode Nerd Font";
          description = "Font of waybar, rofi, mako, swaylock and foot (dom0 and the VMs' terminals). Plymouth keeps its own (boot.plymouth.font).";
        };
        package = mkOption {
          type = types.str;
          default = "nerd-fonts.fira-code";
          example = "jetbrains-mono";
          description = "Attribute name in pkgs of the package with `font.family`. Installed in dom0 and every VM.";
        };
      };
      gap = mkOption {
        type = types.ints.unsigned;
        default = 10;
        description = "Gap in px between windows (niri) and between notification popups (mako).";
      };
      radius = mkOption {
        type = types.ints.unsigned;
        default = 10;
        description = "Corner radius in px of windows (niri), waybar modules and rofi.";
      };
      opacity = mkOption {
        type = types.attrsOf (types.numbers.between 0 1);
        default = { };
        example = {
          window = 1.0;
        };
        description = "Overrides of the transparency levels (0 to 1): window and windowFocused (niri, with nox.desktop.niri.translucency), surface (waybar modules, notifications), launcher (rofi), bar (waybar background), shadow, inactiveRing, inactiveBorder.";
      };
      colors = mkOption {
        type = types.attrsOf hex;
        default = { };
        example = {
          accent = "ff9e64";
        };
        description = "Overrides of the theme's semantic roles (hex without '#'): bg, bgDark, border, fg, fgActive, accent, accentStrong, accent2, muted, urgent, warn, ok, info, shadow. Logo and wallpaper colors follow them where the theme derives them from roles.";
      };
      graphics = mkOption {
        type = types.attrsOf hex;
        default = { };
        example = {
          glow = "ff9e64";
        };
        description = "Overrides of the logo and wallpaper colors (hex without '#'): front, surface, edgeA, edgeB, glow, glow2 (bg and bgDark follow `colors`).";
      };
      labels = mkOption {
        type = types.attrsOf hex;
        default = { };
        example = {
          social = "d1bfff";
        };
        description = "Overrides of the trust label colors (hex without '#'): the border and focus ring of each VM's windows in dom0 (registry `label`). Labels: dom0, unknown, sys, dev, personal, social, untrusted, vault, anon, config.";
      };
      resolution = mkOption {
        type = types.enum [
          "3840x2160"
          "2560x1600"
        ];
        default = "3840x2160";
        description = "Size of the rendered wallpaper and lock screen image (scaled to each output).";
      };
      lock = mkOption {
        # neon: swaylock's ring (desktop/niri.nix) is the logo's o, a tube
        type = types.submodule { options = look config { flavor = "neon"; }; };
        default = { };
        description = "Look of the lock screen image (the logo without its o: swaylock's ring takes its place). flavor defaults to neon, shade and decor to the wallpaper's.";
      };
    };
  }
)
