# NoX options

Generated from the option declarations (`nix build .#options-doc`); do not edit.

## Roles

| Role | Description | Defaults |
| --- | --- | --- |
| `browser` | Browsing. | `explorer = yazi`, `home = {"size":10000}`, `memory = 2048`, `memoryMax = 6144`, `storeGroup = desktop`, `vcpu = 4` |
| `config` | The config repo, the signing key and an editor (nox-config; nox-install sets it up). | `dbus = false`, `githubAgent = false`, `home = {"size":2048}`, `memory = 512`, `memoryMax = 2048`, `storeGroup = desktop` |
| `desktop` | GUI apps over wprs with a file manager. | `explorer = yazi`, `home = {"size":10000}`, `memory = 2048`, `memoryMax = 4096`, `storeGroup = desktop`, `vcpu = 2` |
| `dev` | Software development: editor, language tooling, zsh, zellij, yazi. | `explorer = yazi`, `githubAgent = false`, `home = {"size":20000}`, `memory = 2048`, `memoryMax = 8192`, `storeGroup = dev`, `vcpu = 2` |
| `gaming` | Games with the GPU passed through. | `backup = false`, `dbus = false`, `gpu = true`, `home = {"size":200000}`, `memory = 16384`, `vcpu = 8` |
| `minimal` | Base system only; software comes in imperatively or from the VM's module. | `home = {"size":4096}`, `memory = 1024`, `memoryMax = 2048` |
| `terminal` | Text-mode work in zellij. | `home = {"size":1024}`, `memory = 1024`, `storeGroup = desktop` |
| `windows` | Windows programs under wine (Bottles). | `dbus = false`, `home = {"size":40000}`, `memory = 2048`, `memoryMax = 6144`, `vcpu = 4` |

## App catalog

| App | Package | Name |
| --- | --- | --- |
| `bottles` | (the VM's module) | Bottles |
| `chromium` | `chromium` | Chromium |
| `dbeaver` | `dbeaver-bin` | DBeaver |
| `element` | `element-desktop` | Element |
| `firefox` | `firefox` | Firefox |
| `gimp` | `gimp` | GIMP |
| `inkscape` | `inkscape` | Inkscape |
| `keepassxc` | `keepassxc` | KeePassXC |
| `libreoffice` | `libreoffice` | LibreOffice |
| `nm-applet` | `networkmanagerapplet` | Network |
| `pdfarranger` | `pdfarranger` | PDF Arranger |
| `pinta` | `pinta` | Pinta |
| `telegram` | `telegram-desktop` | Telegram |
| `thunar` | (the VM's module) | Thunar |
| `vesktop` | `vesktop` | Vesktop |
| `vlc` | `vlc` | VLC |
| `zellij` | (the VM's module) | Zellij |
| `zen` | (the VM's module) | Zen |

## Infrastructure VMs

On by default: `sys-firewall`, `sys-net`, `sys-usb`; with `nox.infra.<name>.enable`: `builder`, `disp`, `disp-backup`, `sys-print`, `sys-vpn`.

## Options

### nox\.apps

App catalog: known apps with the right switches; a VM’s ` apps.<id> ` takes these fields and overrides single ones\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.enable



Install the app and derive its desktop entry, waybar icon and tray start\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.package



Attribute path in the VM’s pkgs; null: the VM’s own module installs it\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"element-desktop"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.args



Arguments for every start (desktop entry and tray)\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.binary



Command run in the VM\. Default: the app id\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.categories



Desktop entry categories\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.genericName



Generic name of the desktop entry\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.icon



Icon name (desktop entry, waybar)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.install



Install ` package `; false: the VM’s own module installs the app (a wrapped build, ` programs.firefox `)\. Default: true\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.menu



Desktop entry in dom0’s app menu; false for apps that only run in the tray (nm-applet)\. Default: true\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.mimeType



MIME types the desktop entry opens\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.name



Display name of the desktop entry (“\<name> (\<vm>)”)\. Default: the app id\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.tray



Start into the tray with the session and after the VM (re)starts (vm-tray)\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.trayArgs



Extra arguments for the tray start\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```



*Example:*

```nix
[
  "--hidden"
]
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.unfree



Package is unfree: allowed in this VM by name only, and only in an own store image or a store group marked ` unfree `\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.apps\.\<name>\.x11



Electron app over XWayland (` --ozone-platform=x11 `): a Wayland Electron window hidden to the tray can’t come back under wprs\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.builders



Group builders: ` <name> ` makes the VM ` builder-<name> `, which builds the images of the store groups that name it (` nox.storeGroups.<g>.builder `)\. dom0 takes their images only with the builder’s image key (` services.dom0-update.imageKeys `, ` nox.storeImages.asFiles `)\. Declare them for every machine; per machine ` nox.vms.builder-<name>.enable ` (the VM definitions are evaluated without a host)\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  desktop = {
    hostSSHKey = "ssh-ed25519 AAAA… builder-desktop-vm";
    index = 41;
  };
}
```

*Declared by:*
 - [nixos/registry/builders\.nix](../nixos/registry/builders.nix)



### nox\.builders\.\<name>\.cores



Nix ` cores ` per job (0: all)\. Default: Nix’s (all)\. ` nox update --cores ` overrides it for one run\.



*Type:*
null or (unsigned integer, meaning >=0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/builders\.nix](../nixos/registry/builders.nix)



### nox\.builders\.\<name>\.hostSSHKey



Public key dom0 logs in with (dom0-update; private part ~/\.ssh/builder-\<name>-vm)\. Unset: the file ` ssh-key-builder-<name>-<machine>.pub ` in ` builderKeys ` (nox-install writes it)\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"ssh-ed25519 AAAA… builder-desktop-vm"
```

*Declared by:*
 - [nixos/registry/builders\.nix](../nixos/registry/builders.nix)



### nox\.builders\.\<name>\.index



Last octet of the VM’s addresses (like ` nox.vms.<name>.index `)\.



*Type:*
integer between 1 and 252 (both inclusive)

*Declared by:*
 - [nixos/registry/builders\.nix](../nixos/registry/builders.nix)



### nox\.builders\.\<name>\.maxJobs



Nix ` max-jobs ` of the builder\. Default: one job per 8 GB of ` memoryMax `, at least 2\. ` nox update --max-jobs ` overrides it for one run\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/builders\.nix](../nixos/registry/builders.nix)



### nox\.builders\.\<name>\.memory



Boot memory in MB: it only builds and runs mkfs\.erofs, no evaluation\.



*Type:*
signed integer



*Default:*

```nix
4096
```

*Declared by:*
 - [nixos/registry/builders\.nix](../nixos/registry/builders.nix)



### nox\.builders\.\<name>\.memoryMax



Memory it may grow to (balloon) in MB; max-jobs follows it\.



*Type:*
signed integer



*Default:*

```nix
8192
```

*Declared by:*
 - [nixos/registry/builders\.nix](../nixos/registry/builders.nix)



### nox\.builders\.\<name>\.short



Short alias for the command line tools\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/builders\.nix](../nixos/registry/builders.nix)



### nox\.builders\.\<name>\.storeSize



Size of its store overlay in MB (` nox.vms.<name>.store.size `)\.



*Type:*
signed integer



*Default:*

```nix
60000
```

*Declared by:*
 - [nixos/registry/builders\.nix](../nixos/registry/builders.nix)



### nox\.configVm\.editor



Editor of the config VM (` nox-config edit `); the GUI ones (kate, gnome-text-editor, vscodium, zed) show up in dom0 over wprs\.



*Type:*
one of “gnome-text-editor”, “helix”, “kate”, “nano”, “nvim”, “vscodium”, “zed”



*Default:*

```nix
"nano"
```

*Declared by:*
 - [nixos/roles/config\.nix](../nixos/roles/config.nix)



### nox\.desktop\.compositor



Compositor of dom0’s desktop\. ` null `: none from NoX; bring your own (session, keybinds, window rules), see docs/compositor\.md\. Waybar, rofi, mako, wpaperd, swaylock, foot and the GTK/Qt theme stay\.



*Type:*
null or value “niri” (singular enum)



*Default:*

```nix
"niri"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.foot\.settings



foot’s config (foot\.ini(5)), laid over NoX’s (theme colors, font, scrollback) with lib\.recursiveUpdate\. ` main.locked-title ` and ` security.osc52 ` stay NoX’s: no VM-like window titles, no clipboard access from terminal output\.



*Type:*
attribute set of section of an INI file (attrs of INI atom (null, bool, int, float or string) or a list of them for duplicate keys)



*Default:*

```nix
{ }
```



*Example:*

```nix
{ main.font = "monospace:size=12"; scrollback.lines = 10000; }
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.keyboard\.layout



xkb layout of the compositor’s keyboard (empty: not set)\. The niri module applies it; an own compositor reads it from here\.



*Type:*
string



*Default:*

```nix
config.services.xserver.xkb.layout
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.keyboard\.options



xkb options of the compositor’s keyboard (empty: not set)\. The niri module applies it; an own compositor reads it from here\.



*Type:*
string



*Default:*

```nix
config.services.xserver.xkb.options
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.keyboard\.variant



xkb variant of the compositor’s keyboard (empty: not set)\. The niri module applies it; an own compositor reads it from here\.



*Type:*
string



*Default:*

```nix
config.services.xserver.xkb.variant
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.labels



Window colors per trust label, for the window rules of the compositor (desktop/niri\.nix uses them; with nox\.desktop\.compositor = null the own config applies them)\. Each entry: ` label `, ` appId ` (extended regex on the app id), ` active ` (\#rrggbb: border and focus ring of the focused window), ` inactiveBorder ` and ` inactiveRing ` (\#rrggbbaa)\.



*Type:*
list of attribute set of string *(read only)*



*Default:*
one entry per trust label in use, from the registry and the theme

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.login\.dom0Command



Command in dom0’s terminal tab (empty: the shell)\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "zellij"
  "--layout"
  "tabs"
]
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.login\.terminalTabs



Terminals as tabs of one column at login, in this order: ` dom0 ` (foot) or a VM (its zellij terminal, one per VM; windows are identified by the launch: dom0’s foot by pid, a VM’s by the "\[\<vm>] " app id prefix)\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "dom0"
  "nvim"
  "coding"
]
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.login\.terminalWorkspace



Workspace (name or index) the login terminals are moved to before they join the tabbed column\. null: they stay where the compositor opens them\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"terminal"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.login\.vmTerminal



Command run in a VM (` nox run `) for each VM entry of ` terminalTabs `\. Its process must live as long as its window (the VM’s dedup by the fixed app token relies on that)\. The default needs ` mesa = true ` in the VM\.



*Type:*
list of string



*Default:*

```nix
[
  "zellij"
  "--layout"
  "tabs"
  "terminal"
  "--standalone"
  "-c"
  "main"
]
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.login\.windows



Further windows at login\. Each runs with a fixed app token (` nox run `, NOX_APP_TOKEN), so the VM never starts it twice\.



*Type:*
list of (submodule)



*Default:*

```nix
[ ]
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.login\.windows\.\*\.command



Command in the VM (nox run)\.



*Type:*
list of string



*Default:*

```nix
[ ]
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.login\.windows\.\*\.vm



VM the window runs in\.



*Type:*
string

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.mako\.enable



Whether to enable mako notifications\.



*Type:*
boolean



*Default:*

```nix
true
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.mako\.extraConfig



Lines appended to mako’s config after the top-level options: criteria sections like ` [urgency=high] ` or ` [mode=do-not-disturb] `\.



*Type:*
strings concatenated with “\\n”



*Default:*

```nix
""
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.mako\.settings



mako’s top-level ` key=value ` options (mako(5)); booleans become 1/0\.



*Type:*
attribute set of (boolean or signed integer or string)



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.niri\.defaultBinds



NoX’s keybinds (windows, columns, workspaces, monitors, launchers, media keys, the VM tools; docs/compositor\.md)\. false: none of them, only the binds under ` nox.desktop.niri.settings.binds `; the tools stay commands to bind (` niri-binds `, ` close-guard `, ` vm-clip copy|paste|put `, ` screenrec-region `, ` screenrec-full `, ` nox-notify menu `)\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.niri\.settings



niri’s config as Nix attrs (home-manager’s wayland\.windowManager\.niri\.settings format), written to /etc/niri/config\.kdl and validated at build time\. NoX’s binds are defaults per key: a bind with the same key under ` binds ` replaces the whole NoX bind, ` "Mod+Q" = null ` removes it\.



*Type:*
attribute set of (KDL value)



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.niri\.translucency



Translucent windows with a blurred background (niri window rules)\. false: opaque windows, no blur; rounded corners and the label borders stay\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.plymouth\.enable



Boot splash with the NoX theme (desktop/plymouth\.nix)\. false: no plymouth, the plain boot console\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.rofi\.extraConfig



rasi appended to NoX’s /etc/xdg/rofi/config\.rasi (later sections and properties win)\.



*Type:*
strings concatenated with “\\n”



*Default:*

```nix
""
```



*Example:*

```nix
"window { width: 50em; }"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.rofi\.modi



rofi’s modes, in its config and in the launcher bind (Mod+A)\.



*Type:*
list of string



*Default:*

```nix
[
  "drun"
  "filebrowser"
  "window"
  "run"
]
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.swaylock\.enable



Whether to enable swaylock (Mod+Alt+L)\.



*Type:*
boolean



*Default:*

```nix
true
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.swaylock\.image



Own lock screen image instead of the rendered one (nox-branding)\. With it the ring is the plain one (shown while typing, filled) instead of the logo’s neon o\.



*Type:*
null or absolute path



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.swaylock\.settings



swaylock’s config (` -C /etc/xdg/swaylock/config `)\.



*Type:*
attribute set of (boolean or floating point number or signed integer or absolute path or string)



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme



Desktop theme of dom0: colors, fonts and radii for niri, waybar, rofi, mako, swaylock, foot and GTK/Qt, and the generated wallpaper and lock screen (nix/nox-branding\.nix)\. Defaults to the fleet’s ` nox.theme ` (vms\.nix); set that one, so the VMs follow (a different value here only changes dom0 and warns)\. Single values stay overridable through the modules’ options (e\.g\. nox\.desktop\.niri\.settings, nox\.desktop\.wpaperd\.settings)\.



*Type:*
submodule



*Default:*

```nix
nox.theme (vms.nix)
```



*Example:*

```nix
{
  name = "tokyo-night";
  flavor = "neon";
  decor = [ "stars" ];
  lock.shade = "normal";
}

```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.colors



Overrides of the theme’s semantic roles (hex without ‘\#’): bg, bgDark, border, fg, fgActive, accent, accentStrong, accent2, muted, urgent, warn, ok, info, shadow\. Logo and wallpaper colors follow them where the theme derives them from roles\.



*Type:*
attribute set of string matching the pattern \[0-9a-fA-F]{6}



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  accent = "ff9e64";
}
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.cursor\.package



Attribute name in pkgs of the package with the cursor theme (a name: the fleet’s theme is evaluated without pkgs)\. Installed in dom0 and every VM\.



*Type:*
string



*Default:*

```nix
"bibata-cursors"
```



*Example:*

```nix
"adwaita-icon-theme"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.cursor\.name



Cursor theme (XCursor) of niri, GTK/Qt apps in dom0 and the VMs’ apps over wprs\.



*Type:*
string



*Default:*

```nix
"Bibata-Modern-Ice"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.cursor\.size



Cursor size in px\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
24
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.dark



GTK and Qt apps in their dark variant (dom0 and the VMs: GTK theme, color-scheme, Qt style)\. false = the light variant; the desktop’s own colors come from the theme\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.decor



Sky behind the logo: a crescent moon, stars, both or none\.



*Type:*
list of (one of “moon”, “stars”)



*Default:*

```nix
[
  "moon"
  "stars"
]
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.flavor



Logo style: organic (glossy 3D), neon (glowing tubes) or glitch\.



*Type:*
one of “organic”, “neon”, “glitch”



*Default:*

```nix
"organic"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.font\.package



Attribute name in pkgs of the package with ` font.family `\. Installed in dom0 and every VM\.



*Type:*
string



*Default:*

```nix
"nerd-fonts.fira-code"
```



*Example:*

```nix
"jetbrains-mono"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.font\.family



Font of waybar, rofi, mako, swaylock and foot (dom0 and the VMs’ terminals)\. Plymouth keeps its own (boot\.plymouth\.font)\.



*Type:*
string



*Default:*

```nix
"FiraCode Nerd Font"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.gap



Gap in px between windows (niri) and between notification popups (mako)\.



*Type:*
unsigned integer, meaning >=0



*Default:*

```nix
10
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.graphics



Overrides of the logo and wallpaper colors (hex without ‘\#’): front, surface, edgeA, edgeB, glow, glow2 (bg and bgDark follow ` colors `)\.



*Type:*
attribute set of string matching the pattern \[0-9a-fA-F]{6}



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  glow = "ff9e64";
}
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.labels



Overrides of the trust label colors (hex without ‘\#’): the border and focus ring of each VM’s windows in dom0 (registry ` label `)\. Labels: dom0, unknown, sys, dev, personal, social, untrusted, vault, anon, config\.



*Type:*
attribute set of string matching the pattern \[0-9a-fA-F]{6}



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  social = "d1bfff";
}
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.lock



Look of the lock screen image (the logo without its o: swaylock’s ring takes its place)\. flavor defaults to neon, shade and decor to the wallpaper’s\.



*Type:*
submodule



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.lock\.decor



Sky behind the logo: a crescent moon, stars, both or none\.



*Type:*
list of (one of “moon”, “stars”)



*Default:*

```nix
theme.decor
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.lock\.flavor



Logo style: organic (glossy 3D), neon (glowing tubes) or glitch\.



*Type:*
one of “organic”, “neon”, “glitch”



*Default:*

```nix
"neon"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.lock\.shade



Background of the graphics: the theme’s colors (normal) or pulled 45 % towards black (dark)\. The desktop colors stay as they are\.



*Type:*
one of “normal”, “dark”



*Default:*

```nix
theme.shade
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.name



Theme (desktop/themes/\<name>\.nix): colors for niri, waybar, rofi, mako, swaylock, foot, GTK/Qt, logo and wallpaper; icon theme\.



*Type:*
one of “black”, “catppuccin-mocha”, “dracula”, “nox”, “tokyo-night”



*Default:*

```nix
"nox"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.opacity



Overrides of the transparency levels (0 to 1): window and windowFocused (niri, with nox\.desktop\.niri\.translucency), surface (waybar modules, notifications), launcher (rofi), bar (waybar background), shadow, inactiveRing, inactiveBorder\.



*Type:*
attribute set of (integer or floating point number between 0 and 1 (both inclusive))



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  window = 1.0;
}
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.radius



Corner radius in px of windows (niri), waybar modules and rofi\.



*Type:*
unsigned integer, meaning >=0



*Default:*

```nix
10
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.resolution



Size of the rendered wallpaper and lock screen image (scaled to each output)\.



*Type:*
one of “3840x2160”, “2560x1600”



*Default:*

```nix
"3840x2160"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.theme\.shade



Background of the graphics: the theme’s colors (normal) or pulled 45 % towards black (dark)\. The desktop colors stay as they are\.



*Type:*
one of “normal”, “dark”



*Default:*

```nix
"dark"
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.waybar\.enable



Waybar, dom0’s status bar\. ` false `: no waybar at all (no package, no /etc/xdg/waybar files, no user service)\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.waybar\.settings



Waybar config laid over NoX’s (desktop/waybar\.nix) with ` lib.recursiveUpdate `: attrs merge, a list (e\.g\. ` modules-right `) or a value replaces NoX’s\.



*Type:*
JSON value



*Default:*

```nix
{ }
```



*Example:*

```nix
{ clock.format = "{:%H:%M   %a, %d.%m.%y}"; position = "bottom"; }
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.waybar\.style



CSS appended to NoX’s waybar style\.css (later rules win)\.



*Type:*
strings concatenated with “\\n”



*Default:*

```nix
""
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.waybar\.workspaces



Workspaces on the left of waybar (null: none)\.



*Type:*
null or (submodule)



*Default:*

```nix
niri: { module = "niri/workspaces"; settings.format = "{index}"; }, otherwise null

```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.waybar\.workspaces\.module



waybar’s workspaces module, e\.g\. ` hyprland/workspaces `\.



*Type:*
string

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.waybar\.workspaces\.settings



The module’s waybar settings\.



*Type:*
JSON value



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.wm\.cast



` nox-wm cast window <id>|output <name> `: cast it as a PipeWire stream, print the node id, keep the cast until stdin closes (niri: nox-mutter-cast)\.



*Type:*
null or strings concatenated with “\\n”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.wm\.castTargets



` nox-wm cast-targets `: print what can be shared with a VM (registry ` screenShare `), one per line as ` window	<id>	<label> ` or ` output	<name>	<label> `\. Unset: VMs get no screen\.



*Type:*
null or strings concatenated with “\\n”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.wm\.closeWindow



` nox-wm close-window <id> `: close the window with that id (from focused-window)\.



*Type:*
null or strings concatenated with “\\n”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.wm\.focusedOutput



` nox-wm focused-output `: print the name of the focused output (screenrec-full)\.



*Type:*
null or strings concatenated with “\\n”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.wm\.focusedWindow



` nox-wm focused-window `: print the focused window as ` <id>	<pid>	<app id> ` (empty fields allowed), nothing if none\. Unset: vm-clip refuses, close-guard does nothing\.



*Type:*
null or strings concatenated with “\\n”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.wm\.openTerminals



` nox-wm open-terminals <tab>… `: open the login terminals (nox\.desktop\.login\.terminalTabs; ` dom0 ` or a VM name)\. The compositor identifies each terminal by its launch, not by an app id of the terminal itself: dom0’s by the process, a VM’s by the "\[\<vm>] " app id prefix of that VM’s wprsc\. Unset: vm-autostart leaves them out\.



*Type:*
null or strings concatenated with “\\n”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.wm\.windows



` nox-wm windows `: print the app id of every open window, one per line\. Unset: nox doctor cannot count a VM’s windows\.



*Type:*
null or strings concatenated with “\\n”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.wpaperd\.enable



Whether to enable wpaperd wallpapers\.



*Type:*
boolean



*Default:*

```nix
true
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktop\.wpaperd\.settings



wpaperd’s config (per output: path, …)\.



*Type:*
TOML value



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/desktop](../nixos/desktop)



### nox\.desktopEntries



Desktop entries in dom0: file id → fields as in home-manager’s xdg\.desktopEntries (name, genericName, exec, icon, categories, mimeType, terminal, type, noDisplay)\. Also the source of waybar’s app id → icon mapping\.



*Type:*
attribute set of attribute set of anything



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/dom0/tools/desktop-entries\.nix](../nixos/dom0/tools/desktop-entries.nix)



### nox\.dev\.enable



Whether to enable all of NoX’s debugging and measuring aids (` nox.dev.* `)\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.dev\.buildTiming\.enable



` dom0-update ` (` nox update `) prints the duration of each step
(“dom0-update: timing …”) and logs it to the journal
(` journalctl -t dom0-update `)\. Without it ` nox update ` also hides the
builder VMs’ timing lines (` builder-build `, ` builder-images `) in its
output; the builders’ own journals keep them (` journalctl -t builder-build ` or ` -t builder-images ` in the VM)\.



*Type:*
boolean



*Default:*

```nix
config.nox.dev.enable
```

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.dev\.e2e\.enable



` nox test `: end-to-end checks of the running system after an
update or a large change (scenarios: ` nox test --list `)\. It drives the
live desktop: starts and stops the test VMs (` vms `), opens windows,
compares screenshots with the needles (` needles `) and overwrites
dom0’s clipboard for a moment (saved and written back)\. Copies from the
first to the second test VM are allowed without dom0’s question\.
Run it only on a test machine\.



*Type:*
boolean



*Default:*

```nix
config.nox.dev.enable
```

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.dev\.e2e\.needles



Directory with this machine’s reference screenshots (` <name>.png `, taken with ` nox test --record `); they depend on the screen, the theme and the fonts, so they live in the machine’s config\. null: screenshot steps fail until recorded\.



*Type:*
null or absolute path



*Default:*

```nix
null
```



*Example:*

```nix
./tests/e2e/hp
```

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.dev\.e2e\.vms



Up to two VMs of this machine that nox test may start, stop and fill with test files and clipboard text: use throwaway VMs (disposables)\. Without them only update-state runs; clipboard and copy need two\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "disp"
  "disp-office"
]
```

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.dev\.e2e\.webcam



Camera for the webcam scenario: attached to ` vm ` and detached again; the VM’s run state and the camera’s owner are restored\. null: the scenario is skipped\.



*Type:*
null or (submodule)



*Default:*

```nix
null
```



*Example:*

```nix
{
  device = "webcam";
  vm = "chat";
}
```

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.dev\.e2e\.webcam\.device



USB device name in the registry (` nox usb list `)\.



*Type:*
string

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.dev\.e2e\.webcam\.vm



VM the camera may go to (its allowedOwners)\.



*Type:*
string

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.dev\.timing\.enable



Boot and RAM timing in the journal: dom0 memory samples (unit
` nox-mem `), session start and new windows (user unit ` nox-timing `),
the end of the login tabs; the ` nox-timing [-b N] [--mem] ` report
reads one boot\.



*Type:*
boolean



*Default:*

```nix
config.nox.dev.enable
```

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.dev\.xenTrace\.enable



Xen trace logging and a report of the boot entries on rebuild:
` virtualisation.xen.trace ` (Xen parameters ` loglvl=all guest_loglvl=all `, xenstored and xenconsoled trace) and
` virtualisation.xen.boot.builderVerbosity = "info" ` (diff of the
changed generations when the boot entries are written)\. The guest
consoles are then written to dom0’s disk in ` /var/log/xen/console/ `,
including what is typed and printed in a console login; xenstored logs
at debug level to ` /var/log/xen/xenstored.log `\. Turn it on only on test
and development systems\. The Xen parameters are boot parameters: a
change takes effect after the rebuild and a reboot (xenconsoled and
xenstored read the trace variables when they start)\. Turning it off
deletes no existing logs\.



*Type:*
boolean



*Default:*

```nix
config.nox.dev.enable
```

*Declared by:*
 - [nixos/development/options\.nix](../nixos/development/options.nix)



### nox\.disk\.device



The disk ` nox-install ` partitions (GPT, ESP 1 GB, LUKS2 + ext4) and the machine boots from; null: fileSystems come from the hardware-configuration\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"/dev/disk/by-id/nvme-Samsung_SSD_990_PRO_1TB_S7HDNU0YA17855X"
```



### nox\.dns\.doh

DNS-over-HTTPS (or DNSCrypt) servers as DNS stamps, which sys-net’s dnscrypt-proxy queries; take stamps that carry the server’s IP address (the public resolver list’s do), dnscrypt-proxy gets no other resolver to look a host name up\. Not with ` servers `\. Before a captive portal’s login nothing resolves: ` nox dns native ` switches to the DHCP servers until sys-net restarts, ` nox dns default ` back\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "sdns://AgMAAAAAAAAABzkuOS45LjkADWRucy5xdWFkOS5uZXQKL2Rucy1xdWVyeQ"
]
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.dns\.servers



DNS servers sys-net forwards every query to (plain DNS) instead of the ones the network hands out by DHCP\. Empty with ` doh ` empty too (default): the DHCP servers of the network sys-net is on (router, provider, a train’s captive portal)\. The chain is always VM -> sys-firewall -> sys-net; ` nox dns native ` switches to the DHCP servers until sys-net restarts\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "192.168.178.1"
  "2001:db8::53"
]
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images



Image domains (upstream disk images: Whonix, Kali); manual steps in the docs\. Their ` apps ` only give dom0’s desktop entries (` package ` and ` install ` are not used, the image brings the software)\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.enable



Whether this machine runs the domain (the definition is kept either way)\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps



Apps of the VM; an id from the catalog (nox\.apps) takes its fields from there\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```



*Example:*

```nix
{ element.tray = true; vesktop.enable = false; }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.enable



Install the app and derive its desktop entry, waybar icon and tray start\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.package



Attribute path in the VM’s pkgs; null: the VM’s own module installs it\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"element-desktop"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.args



Arguments for every start (desktop entry and tray)\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.binary



Command run in the VM\. Default: the app id\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.categories



Desktop entry categories\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.genericName



Generic name of the desktop entry\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.icon



Icon name (desktop entry, waybar)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.install



Install ` package `; false: the VM’s own module installs the app (a wrapped build, ` programs.firefox `)\. Default: true\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.menu



Desktop entry in dom0’s app menu; false for apps that only run in the tray (nm-applet)\. Default: true\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.mimeType



MIME types the desktop entry opens\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.name



Display name of the desktop entry (“\<name> (\<vm>)”)\. Default: the app id\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.tray



Start into the tray with the session and after the VM (re)starts (vm-tray)\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.trayArgs



Extra arguments for the tray start\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```



*Example:*

```nix
[
  "--hidden"
]
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.unfree



Package is unfree: allowed in this VM by name only, and only in an own store image or a store group marked ` unfree `\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.apps\.\<name>\.x11



Electron app over XWayland (` --ozone-platform=x11 `): a Wayland Electron window hidden to the tray can’t come back under wprs\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.index



Last octet of the domain’s addresses (admin net, uplink, USB/IP link), its tap and MAC\.



*Type:*
integer between 1 and 254 (both inclusive)

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.label



Trust label: the window border color in dom0\. Default: untrusted\.



*Type:*
null or one of “sys”, “dev”, “personal”, “social”, “untrusted”, “vault”, “anon”, “config”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.images\.\<name>\.short



Short alias for the command line tools\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.infra\.builder\.enable



NoX’s builder VM (module nixos/vms/builder)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixos/registry/infra\.nix](../nixos/registry/infra.nix)



### nox\.infra\.disp\.enable



NoX’s disp VM (module nixos/vms/disp)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixos/registry/infra\.nix](../nixos/registry/infra.nix)



### nox\.infra\.disp-backup\.enable



NoX’s disp-backup VM (module nixos/vms/disp-backup)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixos/registry/infra\.nix](../nixos/registry/infra.nix)



### nox\.infra\.sys-firewall\.enable



NoX’s sys-firewall VM (module nixos/vms/sys-firewall)\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/infra\.nix](../nixos/registry/infra.nix)



### nox\.infra\.sys-net\.enable



NoX’s sys-net VM (module nixos/vms/sys-net)\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/infra\.nix](../nixos/registry/infra.nix)



### nox\.infra\.sys-print\.enable



NoX’s sys-print VM (module nixos/vms/sys-print)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixos/registry/infra\.nix](../nixos/registry/infra.nix)



### nox\.infra\.sys-usb\.enable



NoX’s sys-usb VM (module nixos/vms/sys-usb)\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/infra\.nix](../nixos/registry/infra.nix)



### nox\.infra\.sys-vpn\.enable



NoX’s sys-vpn VM (module nixos/vms/sys-vpn)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixos/registry/infra\.nix](../nixos/registry/infra.nix)



### nox\.install\.keep



Domains that stay enabled in the minimal installation besides the fixed ones (nox-install: the Whonix-Gateway, whose image it downloads)\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "whonix-gateway"
]
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.install\.minimal



Minimal installation: only dom0, sys-net, sys-usb, sys-firewall, the builder and the group builders (` nox.builders `) run on the machine, every other domain counts as disabled\. nox-install installs this variant (` nixosConfigurations.<host>.noxInstall `), ` nox update ` builds the rest after the first boot\. Not meant to be set in a config\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.links\.app



App of the target (` apps.<id> `, also used in its disposable) that gets the link as its last argument\. Needed with ` vm `\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"zen"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.links\.default



` links ` of the VMs that don’t set it (nor their role)\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.links\.vm



Where the VMs’ http(s) links open (VM field ` links `)\. With ` hasDisposable ` on that VM, dom0 asks on every link in a rofi menu: the VM (preselected) or its disposable ` disp-<vm> `, which the first link boots and every further one opens a tab in; Esc or 30 s without a choice opens it nowhere\. dom0 starts the target if it is down\. No disposable itself\. null: every VM opens its links itself\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"net"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.roles



Roles a VM can have (` nox.vms.<name>.role `); NoX brings minimal, terminal, dev, desktop, browser, windows and gaming, more can be added or extended like any module\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.roles\.\<name>\.defaults



Defaults for the fields of the VMs with this role\.



*Type:*
attribute set of anything



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  home = {
    size = 10000;
  };
  memory = 2048;
}
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.roles\.\<name>\.description



What kind of work the role is for\.



*Type:*
string



*Default:*

```nix
""
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.roles\.\<name>\.module



NixOS module of the role in the VM: the NoX building blocks its kind of work needs\. Free software only; apps come from the VM\.



*Type:*
module



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.storeGroups



Shared read-only store images (` storeGroup ` of a VM): trust in the software, not in the VM\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.storeGroups\.\<name>\.builder



Builder VM that builds the group’s image (builder-trust\.md 3\.8): ` builder ` (evaluates everything and builds dom0, default) or a group builder ` builder-<name> ` (` nox.builders.<name> `, builds from the derivations dom0 hands over)\. Only with ` nox.storeImages.asFiles `: dom0 takes the image only with that builder’s image key (` services.dom0-update.imageKeys `)\. The group ` builders ` stays with ` builder `; the builder of ` sys ` builds no other group\.



*Type:*
string



*Default:*

```nix
"builder"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.storeGroups\.\<name>\.description



Where the group’s software comes from\.



*Type:*
string



*Default:*

```nix
""
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.storeGroups\.\<name>\.unfree



Members may bring unfree packages; in any other group the VM’s build fails on one\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme



Desktop theme of the whole fleet: dom0’s desktop (nox\.desktop\.theme takes it as its default) and every VM (foot over wprs, the own niri of e\.g\. godot-gpu)\. Set it here, not per machine, so the VMs follow dom0; options in nox\.desktop\.theme\.



*Type:*
submodule



*Default:*

```nix
{ }
```



*Example:*

```nix
{ name = "tokyo-night"; flavor = "neon"; }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.colors



Overrides of the theme’s semantic roles (hex without ‘\#’): bg, bgDark, border, fg, fgActive, accent, accentStrong, accent2, muted, urgent, warn, ok, info, shadow\. Logo and wallpaper colors follow them where the theme derives them from roles\.



*Type:*
attribute set of string matching the pattern \[0-9a-fA-F]{6}



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  accent = "ff9e64";
}
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.cursor\.package



Attribute name in pkgs of the package with the cursor theme (a name: the fleet’s theme is evaluated without pkgs)\. Installed in dom0 and every VM\.



*Type:*
string



*Default:*

```nix
"bibata-cursors"
```



*Example:*

```nix
"adwaita-icon-theme"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.cursor\.name



Cursor theme (XCursor) of niri, GTK/Qt apps in dom0 and the VMs’ apps over wprs\.



*Type:*
string



*Default:*

```nix
"Bibata-Modern-Ice"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.cursor\.size



Cursor size in px\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
24
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.dark



GTK and Qt apps in their dark variant (dom0 and the VMs: GTK theme, color-scheme, Qt style)\. false = the light variant; the desktop’s own colors come from the theme\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.decor



Sky behind the logo: a crescent moon, stars, both or none\.



*Type:*
list of (one of “moon”, “stars”)



*Default:*

```nix
[
  "moon"
  "stars"
]
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.flavor



Logo style: organic (glossy 3D), neon (glowing tubes) or glitch\.



*Type:*
one of “organic”, “neon”, “glitch”



*Default:*

```nix
"organic"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.font\.package



Attribute name in pkgs of the package with ` font.family `\. Installed in dom0 and every VM\.



*Type:*
string



*Default:*

```nix
"nerd-fonts.fira-code"
```



*Example:*

```nix
"jetbrains-mono"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.font\.family



Font of waybar, rofi, mako, swaylock and foot (dom0 and the VMs’ terminals)\. Plymouth keeps its own (boot\.plymouth\.font)\.



*Type:*
string



*Default:*

```nix
"FiraCode Nerd Font"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.gap



Gap in px between windows (niri) and between notification popups (mako)\.



*Type:*
unsigned integer, meaning >=0



*Default:*

```nix
10
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.graphics



Overrides of the logo and wallpaper colors (hex without ‘\#’): front, surface, edgeA, edgeB, glow, glow2 (bg and bgDark follow ` colors `)\.



*Type:*
attribute set of string matching the pattern \[0-9a-fA-F]{6}



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  glow = "ff9e64";
}
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.labels



Overrides of the trust label colors (hex without ‘\#’): the border and focus ring of each VM’s windows in dom0 (registry ` label `)\. Labels: dom0, unknown, sys, dev, personal, social, untrusted, vault, anon, config\.



*Type:*
attribute set of string matching the pattern \[0-9a-fA-F]{6}



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  social = "d1bfff";
}
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.lock



Look of the lock screen image (the logo without its o: swaylock’s ring takes its place)\. flavor defaults to neon, shade and decor to the wallpaper’s\.



*Type:*
submodule



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.lock\.decor



Sky behind the logo: a crescent moon, stars, both or none\.



*Type:*
list of (one of “moon”, “stars”)



*Default:*

```nix
theme.decor
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.lock\.flavor



Logo style: organic (glossy 3D), neon (glowing tubes) or glitch\.



*Type:*
one of “organic”, “neon”, “glitch”



*Default:*

```nix
"neon"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.lock\.shade



Background of the graphics: the theme’s colors (normal) or pulled 45 % towards black (dark)\. The desktop colors stay as they are\.



*Type:*
one of “normal”, “dark”



*Default:*

```nix
theme.shade
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.name



Theme (desktop/themes/\<name>\.nix): colors for niri, waybar, rofi, mako, swaylock, foot, GTK/Qt, logo and wallpaper; icon theme\.



*Type:*
one of “black”, “catppuccin-mocha”, “dracula”, “nox”, “tokyo-night”



*Default:*

```nix
"nox"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.opacity



Overrides of the transparency levels (0 to 1): window and windowFocused (niri, with nox\.desktop\.niri\.translucency), surface (waybar modules, notifications), launcher (rofi), bar (waybar background), shadow, inactiveRing, inactiveBorder\.



*Type:*
attribute set of (integer or floating point number between 0 and 1 (both inclusive))



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  window = 1.0;
}
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.radius



Corner radius in px of windows (niri), waybar modules and rofi\.



*Type:*
unsigned integer, meaning >=0



*Default:*

```nix
10
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.resolution



Size of the rendered wallpaper and lock screen image (scaled to each output)\.



*Type:*
one of “3840x2160”, “2560x1600”



*Default:*

```nix
"3840x2160"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.theme\.shade



Background of the graphics: the theme’s colors (normal) or pulled 45 % towards black (dark)\. The desktop colors stay as they are\.



*Type:*
one of “normal”, “dark”



*Default:*

```nix
"dark"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.unfree



Unfree packages (pname) allowed in dom0; set where the package is added\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "claude-code"
]
```

*Declared by:*
 - [nixos/dom0/unfree\.nix](../nixos/dom0/unfree.nix)



### nox\.user



dom0’s user: its account (wheel, not a trusted Nix user), autologin into the desktop session, input proxy (xen-usb), nox-rpc questions, VNC sockets\.



*Type:*
string



*Default:*

```nix
"user"
```

*Declared by:*
 - [nixos/dom0/user\.nix](../nixos/dom0/user.nix)



### nox\.vmModule



NixOS module of every NoX VM (role and infrastructure VMs, not image domains): settings for the whole fleet such as time zone and locale\.



*Type:*
module



*Default:*

```nix
{ }
```



*Example:*

```nix
{ time.timeZone = "Europe/Berlin"; }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms



NixOS guests (microvm\.nix on Xen)\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.enable



Whether this machine runs the domain (the definition is kept either way)\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps



Apps of the VM; an id from the catalog (nox\.apps) takes its fields from there\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```



*Example:*

```nix
{ element.tray = true; vesktop.enable = false; }
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.enable



Install the app and derive its desktop entry, waybar icon and tray start\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.package



Attribute path in the VM’s pkgs; null: the VM’s own module installs it\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"element-desktop"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.args



Arguments for every start (desktop entry and tray)\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.binary



Command run in the VM\. Default: the app id\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.categories



Desktop entry categories\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.genericName



Generic name of the desktop entry\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.icon



Icon name (desktop entry, waybar)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.install



Install ` package `; false: the VM’s own module installs the app (a wrapped build, ` programs.firefox `)\. Default: true\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.menu



Desktop entry in dom0’s app menu; false for apps that only run in the tray (nm-applet)\. Default: true\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.mimeType



MIME types the desktop entry opens\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.name



Display name of the desktop entry (“\<name> (\<vm>)”)\. Default: the app id\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.tray



Start into the tray with the session and after the VM (re)starts (vm-tray)\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.trayArgs



Extra arguments for the tray start\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```



*Example:*

```nix
[
  "--hidden"
]
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.unfree



Package is unfree: allowed in this VM by name only, and only in an own store image or a store group marked ` unfree `\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.apps\.\<name>\.x11



Electron app over XWayland (` --ozone-platform=x11 `): a Wayland Electron window hidden to the tray can’t come back under wprs\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.autostart



Start with dom0\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.backup



In ` nox backup --all ` (whole disks)\. Default: true except sys-\* VMs and disposables\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.bluetooth



bluez in the VM (adapter over USB/IP from sys-usb)\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.clipboard



Copy/paste through dom0 (vm-clip): allow, ask (pasting in is free, copying out asks) or deny\. Default: allow\.



*Type:*
null or one of “allow”, “ask”, “deny”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.copy



Files between domains over nox-rpc (vm-copy, nox copy)\.



*Type:*
null or (submodule)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.copy\.incoming



Files into the VM: ask, warn (ask, the user types the VM’s name) or deny\. Default: ask\.



*Type:*
null or one of “ask”, “warn”, “deny”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.copy\.outgoing



Files out of the VM\. Default: deny for sys-\* VMs, else ask\.



*Type:*
null or one of “ask”, “warn”, “deny”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.cpuPool



CPUs (Xen’s numbering, ` xl info -n `) the VM gets to itself while it runs: dom0 moves them from Pool-0 into a cpupool named after the VM before the start and back after the stop (a CPU Xen refuses to move, often CPU 0, stays in Pool-0)\. nox-install proposes the P-cores of a hybrid CPU, else the upper half\. Default: null (Pool-0, shared)\.



*Type:*
null or (list of (unsigned integer, meaning >=0))



*Default:*

```nix
null
```



*Example:*

```nix
lib.range 0 15
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.dbus



Filtered session bus to dom0 (notifications, tray)\. Default: true\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.disposable



Boots empty every time (home and store overlay images are deleted before start and after stop)\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.egress



Outgoing traffic the VM may send through sys-firewall; null: everything\. DNS always through sys-firewall’s resolver\. sys-firewall binds each vif to its MAC and registry address, so another VM cannot send as this one\.



*Type:*
null or (list of (submodule))



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.egress\.\*\.ports



Ports; empty: all ports to that net\.



*Type:*
list of 16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
[ ]
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.egress\.\*\.to



Destination net (CIDR)\.



*Type:*
string

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.explorer

File manager ` explorer ` (Mod+E in dom0) opens in the VM: yazi in foot (roles dev, desktop, browser) or Thunar (installed with its plugins, like ` apps.thunar `)\. Default: not offered\.



*Type:*
null or one of “yazi”, “thunar”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.githubAgent



dom0’s GitHub-only SSH agent in the VM\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.gpu



Passes the machine’s GPU (hardware config) through to the VM\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.hasDisposable



Adds the VM’s disposable ` disp-<name> ` (` nox disp --from <name> `): the same role, apps, module and fields, but empty on every start, label of ` disp `, index + 100, short ` d<short> `, no backup, no autostart, no desktop entries\. Needs a role and a store group (an own store image is not supported yet)\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.home\.image



Image of the /home/user volume; null: home\.img in the VM’s state directory\. An absolute path shares another VM’s home (two starts of one VM that never run together; set ` backup = false ` on the second)\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"/var/lib/microvms/godot/home.img"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.home\.size



Size of the /home/user volume in MB\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.index



Last octet of the domain’s addresses (admin net, uplink, USB/IP link), its tap and MAC\.



*Type:*
integer between 1 and 254 (both inclusive)

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.labTarget



kali may test this VM’s apps over the lab bridge (nox lab attach)\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.label



Trust label: the window border color in dom0\. Default: untrusted\.



*Type:*
null or one of “sys”, “dev”, “personal”, “social”, “untrusted”, “vault”, “anon”, “config”



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.links



http(s) links opened in the VM (xdg-open, ` $BROWSER `) open in ` nox.links.vm ` instead; localhost links stay in the VM’s own browser\. Never for the target itself, its disposable, or sys-\* VMs\. Default: ` nox.links.default `\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.memPriority



RAM balancer priority (higher grows first)\. Default: 0\.



*Type:*
null or signed integer



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.memory



RAM at boot in MB\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.memoryMax



RAM the balancer may grow the VM to, in MB; null: fixed at ` memory `\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.mesa



Mesa in the VM (` hardware.graphics `): OpenGL/EGL/Vulkan for apps such as ` zellij terminal `; without a GPU it renders in software (llvmpipe)\. ` gpu ` passes the real graphics card through\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.microphone



dom0’s microphone for apps in the VM (wprs VMs), only while dom0 allows it: ` nox mic on|off ` (off after every boot)\. Without it the VM can play sound but never record\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.module



NixOS module with what is the VM’s own (packages, files, services), on top of its role\.



*Type:*
null or module



*Default:*

```nix
null
```



*Example:*

```nix
./vms/php.nix
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.role



Kind of work in the VM (nox\.roles): its base software and the defaults of the fields below\. null: no role, the VM’s module comes from the user’s own definitions\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"dev"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.screenShare



Apps in the VM may share a screen (portal ScreenCast, wprs VMs): dom0 asks every time which window or output of the whole desktop, in rofi, and sends only that picture\. The VM’s apps then use its own session bus; notifications and the tray still reach dom0 (nox-bus-bridge)\. Default: false\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.short



Short alias for the command line tools\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.store\.maxFree



Free space in the store overlay in MB up to which such a collection deletes dead paths: ` store.minFree ` triggers it, this is its target\. Default (null): 30 % of the overlay\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.store\.minFree



Free space in the store overlay in MB below which Nix collects garbage during a build or download\. Every VM with a store overlay (builder, VMs with ` services.persistentStoreOverlay `)\. Default (null): 15 % of the overlay\. In the builder this is the only GC: its store stays nearly full, which keeps build tools and old paths for fast rebuilds\. The other VMs also collect all dead paths after each boot and daily (` services.persistentStoreOverlay.gcTimer `)\. On a small disk set it and ` store.maxFree ` higher (e\.g\. builder 40000/60000) or ` store.size ` lower: less space used in dom0, longer builds (cost not measured)\. Must stay below ` store.maxFree `\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.store\.size



Size of the persistent store overlay in MB (new store paths built or fetched in the VM)\. Read by the builder (default 100000, registry/infra\.nix)\. The image is created once: a bigger value needs the existing image grown by hand (truncate, e2fsck -f, resize2fs) or deleted (empty cache)\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.storeGroup



Shared read-only store image (nox\.storeGroups); null: an image of its own\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.uplink



Driver domain that serves the VM’s uplink (sys-firewall, sys-vpn, sys-net); null: offline\.



*Type:*
null or string



*Default:*

```nix
"sys-firewall"
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.vcpu



Virtual CPUs\. Default: 1\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)



### nox\.vms\.\<name>\.wprsSharedMemory



wprs sends window pixels through Xen grant-shared memory instead of the stream (much less CPU in dom0 and the VM), falling back to the stream when that fails\. Default: true\.



*Type:*
null or boolean



*Default:*

```nix
null
```

*Declared by:*
 - [nixos/registry/vms\.nix](../nixos/registry/vms.nix)


