# Desktop of dom0: the compositor (nox.desktop.compositor, niri by default),
# waybar, rofi, mako, wpaperd, swaylock, foot, GTK/Qt theme. Every config
# file lives in /etc (niri: /etc/niri/config.kdl, the rest under /etc/xdg).
{
  config,
  lib,
  pkgs,
  vmRegistry,
  ...
}:
let
  cfg = config.nox.desktop;
  theme = import ./theme.nix {
    inherit lib;
    inherit (cfg) theme;
  };

  # niri's settings: attrs → KDL (home-manager's wayland.windowManager.niri
  # conventions: `_args`, `_props`, `_children`)
  kdlValue =
    with lib.types;
    nullOr (oneOf [
      bool
      int
      float
      str
      (attrsOf kdlValue)
      (listOf kdlValue)
    ])
    // {
      description = "KDL value";
    };

  toml = pkgs.formats.toml { };

  # mako: nox.desktop.mako.settings as top-level `key=value` lines, then the
  # criteria sections (extraConfig)
  makoValue = v: if lib.isBool v then (if v then "1" else "0") else toString v;
  makoConfig = pkgs.writeText "mako-config" (
    lib.concatStrings (lib.mapAttrsToList (n: v: "${n}=${makoValue v}\n") cfg.mako.settings)
    + cfg.mako.extraConfig
    + "\n"
  );

  # Waybar bell (`custom/notifications`, signal 8) and rofi menu for mako.
  # mako has no control center: the list comes from makoctl (current plus
  # history). `status` prints waybar JSON (bell or do-not-disturb);
  # `refresh` makes waybar re-run it after the menu or dnd changed the mode.
  # Unverified against the packaged mako: the JSON field names (id,
  # app_name, summary, body; the jq below also accepts app-name).
  noxNotify = pkgs.writeShellScriptBin "nox-notify" ''
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.jq
        pkgs.mako
        pkgs.procps
        pkgs.rofi
        pkgs.systemd
        pkgs.wl-clipboard
      ]
    }:$PATH
    dnd=do-not-disturb

    # The process is `.waybar-wrapped` (pkill -x waybar never matched); only
    # the main process: RTMIN+8 would end the modules' scripts
    refresh() { systemctl --user kill --kill-whom=main -s SIGRTMIN+8 waybar.service || true; }

    # JSON lines {id, app, summary, body} of `makoctl list` / `makoctl history`
    entries() {
      makoctl "$1" -j 2>/dev/null | jq -c '.[]? | {
        id,
        app: (.app_name // .["app-name"] // ""),
        summary: (.summary // ""),
        body: (.body // "")
      }' 2>/dev/null || true
    }

    # The bell shows the do-not-disturb state only, no count (user,
    # 2026-12-04: a count went stale until the next click)
    status() {
      if makoctl mode 2>/dev/null | grep -qx "$dnd"; then
        icon=$(printf '')
        cls=dnd
      else
        icon=$(printf '')
        cls=on
      fi
      jq -nc --arg text "$icon" --arg class "$cls" --arg tip "Notifications" \
        '{text: $text, class: $class, tooltip: $tip}'
    }

    pick() {
      rofi -dmenu -i -theme /etc/xdg/rofi/config.rasi "$@"
    }

    # Notification text: markup tags dropped, the basic entities decoded
    # ([39] | implode: an apostrophe inside the single-quoted jq program)
    plain='def plain: gsub("<[^>]*>"; "") | gsub("&lt;"; "<") | gsub("&gt;"; ">")
      | gsub("&quot;"; "\"") | gsub("&apos;"; [39] | implode) | gsub("&amp;"; "&");'

    # Copy a notification as text into dom0's clipboard: summary, an empty
    # line, the body (only the body when there is no summary)
    copy() {
      printf '%s' "$1" | jq -j "$plain"'
        (.summary | plain) as $s | (.body | plain) as $b
        | if $s == "" then $b elif $b == "" then $s else $s + "\n\n" + $b end' \
        | wl-copy
    }

    menu() {
      list=$(
        entries list | jq -c '. + {kind: "visible"}'
        entries history | jq -c '. + {kind: "history"}'
      )
      # Three lines per entry: app and summary, then the first two non-empty
      # lines of the body; entries end with NUL (-sep)
      choice=$(
        {
          printf 'Clear all\0Toggle do not disturb\0'
          printf '%s\n' "$list" | jq -jR "$plain"'fromjson?
            | [ (if .kind == "history" then "[old] " else "" end)
                + (if .app == "" then "" else .app + ": " end)
                + (.summary | plain | gsub("[\\n\\t]"; " ")) ]
              + ([.body | plain | gsub("\t"; " ") | split("\n")[] | select(test("\\S"))] | .[:2])
            | join("\n") + ([0] | implode)'
        } | pick -format i -sep '\0' -eh 3 -p Notifications
      ) || exit 0
      case "$choice" in
        0)
          makoctl dismiss -a -h
          # makoctl cannot empty the history; a restart does
          systemctl --user restart mako.service
          ;;
        1) makoctl mode -t "$dnd" ;;
        *)
          entry=$(printf '%s\n' "$list" | sed -n "$((choice - 1))p")
          kind=$(printf '%s' "$entry" | jq -r .kind)
          id=$(printf '%s' "$entry" | jq -r .id)
          if [ "$kind" = visible ]; then
            act=$(printf 'Open\nDismiss\nCopy\n' | pick -p "$(printf '%s' "$entry" | jq -r .summary)") || exit 0
            case "$act" in
              Open) makoctl invoke -n "$id" ;;
              Dismiss) makoctl dismiss -n "$id" ;;
              Copy) copy "$entry" ;;
            esac
          else
            # Expired entries can't be addressed by makoctl: show or copy the text
            act=$(printf 'Show\nCopy\n' | pick -p "$(printf '%s' "$entry" | jq -r .summary)") || exit 0
            case "$act" in
              Show)
                rofi -e "$(printf '%s' "$entry" | jq -r '.summary + "\n" + .body')" \
                  -theme /etc/xdg/rofi/config.rasi || true
                ;;
              Copy) copy "$entry" ;;
            esac
          fi
          ;;
      esac
      refresh
    }

    case "''${1:-}" in
      status) status ;;
      refresh) refresh ;;
      menu) menu ;;
      dnd)
        makoctl mode -t "$dnd"
        refresh
        ;;
      *)
        echo "usage: nox-notify status|menu|dnd|refresh" >&2
        exit 2
        ;;
    esac
  '';
  wpaperdConfig = toml.generate "wpaperd-wallpaper" cfg.wpaperd.settings;
  swaylockConfig = pkgs.writeText "swaylock-config" (
    lib.concatStrings (
      lib.mapAttrsToList (
        n: v:
        if v == false then
          ""
        else
          (if v == true then n else n + "=" + (if builtins.isPath v then "${v}" else toString v)) + "\n"
      ) cfg.swaylock.settings
    )
  );

  # Session services as home-manager had them (graphical-session.target)
  sessionService = {
    partOf = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    wantedBy = [ "graphical-session.target" ];
    unitConfig.ConditionEnvironment = "WAYLAND_DISPLAY";
  };
in
{
  imports = [
    ./session.nix
    ./niri.nix
    ./waybar.nix
    ./rofi.nix
    ./gtk-qt.nix
    ./foot.nix
    ./plymouth.nix
  ];

  options.nox.desktop = {
    compositor = lib.mkOption {
      type = lib.types.nullOr (lib.types.enum [ "niri" ]);
      default = "niri";
      description = "Compositor of dom0's desktop. `null`: none from NoX; bring your own (session, keybinds, window rules), see docs/compositor.md. Waybar, rofi, mako, wpaperd, swaylock, foot and the GTK/Qt theme stay.";
    };
    # Compositor hooks: shell snippets behind `nox-wm <command>`
    # (desktop/session.nix), used by vm-clip, close-guard, screenrec-full,
    # vm-autostart, nox doctor and screen sharing (dom0/screencast.nix). The
    # compositor module sets them
    # (desktop/niri.nix); with nox.desktop.compositor = null the own config
    # writes them. Unset: the command fails, the tools fall back or refuse.
    wm =
      lib.mapAttrs
        (
          _: description:
          lib.mkOption {
            type = lib.types.nullOr lib.types.lines;
            default = null;
            inherit description;
          }
        )
        {
          focusedWindow = "`nox-wm focused-window`: print the focused window as `<id>\t<pid>\t<app id>` (empty fields allowed), nothing if none. Unset: vm-clip refuses, close-guard does nothing.";
          windows = "`nox-wm windows`: print the app id of every open window, one per line. Unset: nox doctor cannot count a VM's windows.";
          closeWindow = "`nox-wm close-window <id>`: close the window with that id (from focused-window).";
          focusedOutput = "`nox-wm focused-output`: print the name of the focused output (screenrec-full).";
          openTerminals = "`nox-wm open-terminals <tab>…`: open the login terminals (nox.desktop.login.terminalTabs; `dom0` or a VM name). The compositor identifies each terminal by its launch, not by an app id of the terminal itself: dom0's by the process, a VM's by the \"[<vm>] \" app id prefix of that VM's wprsc. Unset: vm-autostart leaves them out.";
          castTargets = "`nox-wm cast-targets`: print what can be shared with a VM (registry `screenShare`), one per line as `window\t<id>\t<label>` or `output\t<name>\t<label>`. Unset: VMs get no screen.";
          cast = "`nox-wm cast window <id>|output <name>`: cast it as a PipeWire stream, print the node id, keep the cast until stdin closes (niri: nox-mutter-cast).";
        };

    # The user's windows at login (vm-autostart, at session start and from
    # nox start|restart after a VM's (re)start)
    login = {
      terminalTabs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [
          "dom0"
          "nvim"
          "coding"
        ];
        description = "Terminals as tabs of one column at login, in this order: `dom0` (foot) or a VM (its zellij terminal, one per VM; windows are identified by the launch: dom0's foot by pid, a VM's by the \"[<vm>] \" app id prefix).";
      };
      terminalWorkspace = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "terminal";
        description = "Workspace (name or index) the login terminals are moved to before they join the tabbed column. null: they stay where the compositor opens them.";
      };
      vmTerminal = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "zellij"
          "--layout"
          "tabs"
          "terminal"
          "--standalone"
          "-c"
          "main"
        ];
        description = "Command run in a VM (`nox run`) for each VM entry of `terminalTabs`. Its process must live as long as its window (the VM's dedup by the fixed app token relies on that). The default needs `mesa = true` in the VM.";
      };
      dom0Command = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [
          "zellij"
          "--layout"
          "tabs"
        ];
        description = "Command in dom0's terminal tab (empty: the shell).";
      };
      windows = lib.mkOption {
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              vm = lib.mkOption {
                type = lib.types.str;
                description = "VM the window runs in.";
              };
              command = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                description = "Command in the VM (nox run).";
              };
            };
          }
        );
        default = [ ];
        description = "Further windows at login. Each runs with a fixed app token (`nox run`, NOX_APP_TOKEN), so the VM never starts it twice.";
      };
    };
    theme = lib.mkOption {
      type = import ./theme-type.nix { inherit lib; };
      # The fleet's theme (registry nox.theme), which the VMs follow too
      default = vmRegistry.theme;
      defaultText = lib.literalExpression "nox.theme (vms.nix)";
      example = lib.literalExpression ''
        {
          name = "tokyo-night";
          flavor = "neon";
          decor = [ "stars" ];
          lock.shade = "normal";
        }
      '';
      description = "Desktop theme of dom0: colors, fonts and radii for niri, waybar, rofi, mako, swaylock, foot and GTK/Qt, and the generated wallpaper and lock screen (nix/nox-branding.nix). Defaults to the fleet's `nox.theme` (vms.nix); set that one, so the VMs follow (a different value here only changes dom0 and warns). Single values stay overridable through the modules' options (e.g. nox.desktop.niri.settings, nox.desktop.wpaperd.settings).";
    };
    # Defaults to the system's xkb settings, which nox-install writes
    keyboard = lib.genAttrs [ "layout" "variant" "options" ] (
      name:
      lib.mkOption {
        type = lib.types.str;
        default = config.services.xserver.xkb.${name};
        defaultText = lib.literalExpression "config.services.xserver.xkb.${name}";
        description = "xkb ${name} of the compositor's keyboard (empty: not set). The niri module applies it; an own compositor reads it from here.";
      }
    );
    # Trust label per VM (registry `label`, absent = untrusted) as window
    # colors on the "[<vm>] " app id prefix that dom0's wprsc sets
    # (`--app-id-prefix`, dom0/tools/vm-gui.nix, nox run; "[<vm>]" alone for
    # windows without an app id). A VM cannot fake it: its own app id only
    # follows the prefix. dom0's color only for app ids that don't start
    # with "["; windows matching neither (a dom0 window without an app id)
    # keep the compositor's default
    labels = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.str);
      readOnly = true;
      default =
        map
          (
            l:
            l
            // {
              active = theme.label.${l.label};
              inactiveBorder = theme.labelWithAlpha l.label theme.opacity.inactiveBorder;
              inactiveRing = theme.labelWithAlpha l.label theme.opacity.inactiveRing;
            }
          )
          (
            [
              {
                label = "dom0";
                appId = "^[^\\[]";
              }
            ]
            ++ lib.mapAttrsToList (label: vms: {
              inherit label;
              appId = "^\\[(${lib.concatMapStringsSep "|" (vm: vm.name) vms})\\]( |$)";
            }) (lib.groupBy (vm: vm.label or "untrusted") (vmRegistry.vms ++ vmRegistry.imageDomains))
          );
      defaultText = lib.literalMD "one entry per trust label in use, from the registry and the theme";
      description = "Window colors per trust label, for the window rules of the compositor (desktop/niri.nix uses them; with nox.desktop.compositor = null the own config applies them). Each entry: `label`, `appId` (extended regex on the app id), `active` (#rrggbb: border and focus ring of the focused window), `inactiveBorder` and `inactiveRing` (#rrggbbaa).";
    };
    waybar = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Waybar, dom0's status bar. `false`: no waybar at all (no package, no /etc/xdg/waybar files, no user service).";
      };
      settings = lib.mkOption {
        inherit (pkgs.formats.json { }) type;
        default = { };
        example = lib.literalExpression ''{ clock.format = "{:%H:%M   %a, %d.%m.%y}"; position = "bottom"; }'';
        description = "Waybar config laid over NoX's (desktop/waybar.nix) with `lib.recursiveUpdate`: attrs merge, a list (e.g. `modules-right`) or a value replaces NoX's.";
      };
      style = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = "CSS appended to NoX's waybar style.css (later rules win).";
      };
      workspaces = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.submodule {
            options = {
              module = lib.mkOption {
                type = lib.types.str;
                description = "waybar's workspaces module, e.g. `hyprland/workspaces`.";
              };
              settings = lib.mkOption {
                inherit (pkgs.formats.json { }) type;
                default = { };
                description = "The module's waybar settings.";
              };
            };
          }
        );
        default =
          if cfg.compositor == "niri" then
            {
              module = "niri/workspaces";
              settings.format = "{index}";
            }
          else
            null;
        defaultText = lib.literalExpression ''
          niri: { module = "niri/workspaces"; settings.format = "{index}"; }, otherwise null
        '';
        description = "Workspaces on the left of waybar (null: none).";
      };
    };
    niri = {
      settings = lib.mkOption {
        type = lib.types.attrsOf kdlValue;
        default = { };
        description = "niri's config as Nix attrs (home-manager's wayland.windowManager.niri.settings format), written to /etc/niri/config.kdl and validated at build time. NoX's binds are defaults per key: a bind with the same key under `binds` replaces the whole NoX bind, `\"Mod+Q\" = null` removes it.";
      };
      defaultBinds = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "NoX's keybinds (windows, columns, workspaces, monitors, launchers, media keys, the VM tools; docs/compositor.md). false: none of them, only the binds under `nox.desktop.niri.settings.binds`; the tools stay commands to bind (`niri-binds`, `close-guard`, `vm-clip copy|paste|put`, `screenrec-region`, `screenrec-full`, `nox-notify menu`).";
      };
      translucency = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Translucent windows with a blurred background (niri window rules). false: opaque windows, no blur; rounded corners and the label borders stay.";
      };
    };
    mako = {
      enable = lib.mkEnableOption "mako notifications" // {
        default = true;
      };
      settings = lib.mkOption {
        type =
          with lib.types;
          attrsOf (oneOf [
            bool
            int
            str
          ]);
        default = { };
        description = "mako's top-level `key=value` options (mako(5)); booleans become 1/0.";
      };
      extraConfig = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = "Lines appended to mako's config after the top-level options: criteria sections like `[urgency=high]` or `[mode=do-not-disturb]`.";
      };
    };
    wpaperd = {
      enable = lib.mkEnableOption "wpaperd wallpapers" // {
        default = true;
      };
      settings = lib.mkOption {
        inherit (toml) type;
        default = { };
        description = "wpaperd's config (per output: path, …).";
      };
    };
    swaylock = {
      enable = lib.mkEnableOption "swaylock (Mod+Alt+L)" // {
        default = true;
      };
      image = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Own lock screen image instead of the rendered one (nox-branding). With it the ring is the plain one (shown while typing, filled) instead of the logo's neon o.";
      };
      settings = lib.mkOption {
        type =
          with lib.types;
          attrsOf (oneOf [
            bool
            float
            int
            path
            str
          ]);
        default = { };
        description = "swaylock's config (`-C /etc/xdg/swaylock/config`).";
      };
    };
    foot.settings = lib.mkOption {
      inherit (pkgs.formats.ini { listsAsDuplicateKeys = true; }) type;
      default = { };
      example = lib.literalExpression ''{ main.font = "monospace:size=12"; scrollback.lines = 10000; }'';
      description = "foot's config (foot.ini(5)), laid over NoX's (theme colors, font, scrollback) with lib.recursiveUpdate. `main.locked-title` and `security.osc52` stay NoX's: no VM-like window titles, no clipboard access from terminal output.";
    };
    rofi = {
      modi = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "drun"
          "filebrowser"
          "window"
          "run"
        ];
        description = "rofi's modes, in its config and in the launcher bind (Mod+A).";
      };
      extraConfig = lib.mkOption {
        type = lib.types.lines;
        default = "";
        example = "window { width: 50em; }";
        description = "rasi appended to NoX's /etc/xdg/rofi/config.rasi (later sections and properties win).";
      };
    };
    plymouth.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Boot splash with the NoX theme (desktop/plymouth.nix). false: no plymouth, the plain boot console.";
    };
  };

  config = lib.mkMerge [
    {
      # The VMs only see nox.theme (registry): a different dom0 theme splits
      # the look. Without NoX's compositor: what is left to do
      # (docs/compositor.md)
      warnings =
        lib.optional (cfg.theme != vmRegistry.theme)
          "nox.desktop.theme differs from nox.theme (vms.nix): the VMs keep nox.theme. Set the theme in vms.nix to change both."
        ++ lib.optionals (cfg.compositor == null) (
          let
            unset = lib.attrNames (lib.filterAttrs (_: v: v == null) cfg.wm);
          in
          lib.optional (unset != [ ])
            "nox.desktop.compositor is null and nox.desktop.wm.{${lib.concatStringsSep "," unset}} unset: vm-clip refuses without focusedWindow, close-guard and screenrec-full do nothing, vm-autostart leaves out the login terminals, VMs get no screen to share (docs/compositor.md)."
          ++ lib.optional (
            cfg.niri.settings != { }
          ) "nox.desktop.niri.settings is set, but nox.desktop.compositor is null: ignored."
        );
    }
    (lib.mkIf cfg.mako.enable {
      # at-spi2-core: no "AT-SPI: Error retrieving accessibility bus" noise
      environment = {
        systemPackages = [
          pkgs.mako
          noxNotify
          pkgs.at-spi2-core
        ];
        etc."nox/mako/config".source = makoConfig;
      };
      systemd.user.services.mako = sessionService // {
        description = "Mako notification daemon";
        documentation = [ "https://github.com/emersion/mako" ];
        restartTriggers = [ makoConfig ];
        serviceConfig = {
          Type = "dbus";
          BusName = "org.freedesktop.Notifications";
          ExecStart = "${lib.getExe pkgs.mako} --config /etc/nox/mako/config";
          Restart = "on-failure";
        };
      };
    })
    (lib.mkIf cfg.wpaperd.enable {
      environment.systemPackages = [ pkgs.wpaperd ];
      environment.etc."xdg/wpaperd/wallpaper.toml".source = wpaperdConfig;
      systemd.user.services.wpaperd = sessionService // {
        description = "wpaperd";
        restartTriggers = [ wpaperdConfig ];
        serviceConfig = {
          ExecStart = "${lib.getExe pkgs.wpaperd} -c /etc/xdg/wpaperd/wallpaper.toml";
          Restart = "always";
          RestartSec = "10";
        };
      };
    })
    (lib.mkIf cfg.swaylock.enable {
      environment.systemPackages = [ pkgs.swaylock ];
      environment.etc."xdg/swaylock/config".source = swaylockConfig;
    })
  ];
}
