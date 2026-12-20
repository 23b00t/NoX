# The desktop theme: colors, transparency, radii and fonts for niri, waybar,
# rofi, mako, swaylock, foot and GTK/Qt, plus the colors of the NoX logo
# and wallpaper (`graphics`, nix/nox-branding.nix). The colors come from one
# data file per theme in ./themes; nox.desktop.theme picks it (`name`) and
# overrides single roles (`colors`, `graphics`, `labels`).
# Usage: `theme = import ./theme.nix { inherit lib; inherit (config.nox.desktop) theme; };`
# (VMs: `inherit (vmRegistry) theme;`, the fleet's nox.theme)
{
  lib,
  # nox.desktop.theme (name, dark, cursor, font, gap, radius, opacity, colors,
  # graphics and labels are read here)
  theme ? { },
}:
let
  name = theme.name or "nox";
  data = import (./themes + "/${name}.nix");

  # 0.0-1.0 -> two hex digits
  alphaHex =
    a: lib.toLower (lib.fixedWidthString 2 "0" (lib.toHexString (builtins.floor (a * 255 + 0.5))));
in
rec {
  inherit name;
  inherit (data) palette icons;

  # GTK/Qt apps dark or light, and the cursor (nox.theme.dark/cursor; the
  # package is a pkgs attribute name, pick it with cursorPackage pkgs)
  dark = theme.dark or true;
  cursor = {
    name = "Bibata-Modern-Ice";
    size = 24;
    package = "bibata-cursors";
  }
  // theme.cursor or { };
  cursorPackage = pkgs: lib.getAttrFromPath (lib.splitString "." cursor.package) pkgs;

  # Semantic roles, hex without '#' (swaylock wants it that way)
  raw = data.raw // theme.colors or { };

  # Logo and wallpaper roles, hex without '#'; bg and bgDark are the
  # desktop's (branding/gen.py's palettes are the reference)
  graphics = {
    inherit (raw) bg bgDark;
  }
  // data.graphics raw
  // theme.graphics or { };

  # Trust labels (vms/registry.nix `label`): window border and focus ring per
  # VM in niri, hex without '#'; dom0 = titles not starting with "[" (VM
  # windows always carry wprsc's "[<vm>] " prefix), unknown = everything else
  # (e.g. a VM window without a title): never dom0's color. nox.theme.labels
  # overrides single colors
  labelRaw = data.labels // theme.labels or { };
  label = lib.mapAttrs (_: c: "#${c}") labelRaw;
  labelWithAlpha = l: a: "${label.${l}}${alphaHex a}";

  # Same roles as "#rrggbb" for CSS, KDL and rasi
  color = lib.mapAttrs (_: c: "#${c}") raw;

  # Transparency levels
  opacity = {
    surface = 0.8; # waybar modules, notifications
    launcher = 0.97; # all rofi menus
    bar = 0.1; # waybar background (on black)
    shadow = 0.44;
    inactiveRing = 0.8;
    inactiveBorder = 0.5; # label border of unfocused windows
    window = 0.85; # niri, with nox.desktop.niri.translucency
    windowFocused = 0.9;
  }
  // theme.opacity or { };

  # "#rrggbbaa" / "rrggbbaa" from a role name and an opacity
  withAlpha = role: a: "${color.${role}}${alphaHex a}";
  rawWithAlpha = role: a: "${raw.${role}}${alphaHex a}";

  # Corner radii in px; `radius` matches niri's geometry-corner-radius
  radius = theme.radius or 10;
  radiusInner = 6;

  # Gap between windows (niri) and between notification popups (mako)
  gap = theme.gap or 10;

  # Family and package from nox.theme.font (package: a pkgs attribute name,
  # pick it with fontPackage pkgs)
  font = {
    family = theme.font.family or "FiraCode Nerd Font";
    package = theme.font.package or "nerd-fonts.fira-code";
    barSize = 14; # px, waybar
    launcherSize = 11; # pt, rofi
    lockSize = 18; # px, swaylock: "Verifying" fits inside the ring (radius 70)
  };
  fontPackage = pkgs: lib.getAttrFromPath (lib.splitString "." font.package) pkgs;

  # mako: notification popups
  notifications = {
    width = 420; # px, popup
    iconSize = 64;
    summarySize = 16; # px
    bodySize = 15; # px
  };

  # foot (foot.ini sections); dom0 (desktop/foot.nix) and the VMs over wprs
  # (vms/modules/wprs.nix)
  foot = {
    # Medium: Regular looked thin in foot next to kitty (kitty thickens
    # glyphs, foot does not); bold set explicitly, foot derives it otherwise.
    # Fallback for symbols FiraCode lacks (desktop/symbols-font.nix) and
    # emoji (termusic's highlight symbols)
    main = {
      font = "${font.family}:style=Medium:size=11.5, Noto Sans Symbols 2:size=11.5, FreeMono:size=11.5, Noto Color Emoji:size=11.5";
      font-bold = "${font.family}:style=Bold:size=11.5, Noto Sans Symbols 2:size=11.5, FreeMono:size=11.5, Noto Color Emoji:size=11.5";
    };
    scrollback.lines = 2000;
    mouse.hide-when-typing = "yes";
    colors-dark = data.terminal;
  };
}
