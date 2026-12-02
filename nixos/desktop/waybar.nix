{
  pkgs,
  lib,
  config,
  ...
}:
let
  ws = config.nox.desktop.waybar.workspaces;
  theme = import ./theme.nix {
    inherit lib;
    inherit (config.nox.desktop) theme;
  };

  # custom/cputemp, custom/vm-mic (also run by dom0 for the GUI domain)
  status = import ./status.nix { inherit pkgs theme; };
  inherit (status) vmMic;
  # The GUI domain: dom0's values from /run/xen-stats (vms/sys-gui)
  host = config.nox.desktop.waybar.hostStatus;
  hostBacklight = host && config.nox.desktop.waybar.hostBacklight;
  # The GUI domain: a value of dom0 from /run/xen-stats, printed at start and
  # whenever sys-gui's nox-gui-status renames a new one in (inotify, no
  # polling: a key press shows within ms, no "No such file" before the
  # first value)
  hostWatch =
    name:
    pkgs.writeShellScript "waybar-host-${name}" ''
      f=/run/xen-stats/${name}
      show() {
        local v
        [ -r "$f" ] || return 0
        v="$(<"$f")"
        [ -z "$v" ] || printf '%s\n' "$v"
      }
      # The watch first, then the current value (no change missed between)
      coproc watch { exec ${pkgs.inotify-tools}/bin/inotifywait -m -e moved_to,close_write --format %f /run/xen-stats 2>&1; }
      # (on stderr: "Setting up watches.", "Watches established.")
      while IFS= read -r l <&"''${watch[0]}"; do
        [ "$l" != "Watches established." ] || break
      done
      show
      while IFS= read -r n <&"''${watch[0]}"; do
        [ "$n" != ${name} ] || show
      done
    '';
  # A module's exec: in the GUI domain the watcher (waybar starts it again
  # 5 s after it ended), in dom0 the file every <interval> s
  fromStats =
    name: interval:
    if host then
      ''"exec": "${hostWatch name}", "restart-interval": 5''
    else
      ''"exec": "cat /run/xen-stats/${name}", "interval": ${toString interval}'';
  hostModules = ''

    // The GUI domain: dom0's backlight, volume and battery (dom0/gui-domain.nix)
    ${lib.optionalString hostBacklight ''
      "custom/backlight": {
        "return-type": "json",
        ${fromStats "backlight" 1},
        "on-scroll-up": "brightnessctl set +5%",
        "on-scroll-down": "brightnessctl set 5%-"
      },
    ''}
    "custom/volume": {
      "return-type": "json",
      ${fromStats "volume" 1},
      "on-click": "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle",
      "on-scroll-up": "wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+",
      "on-scroll-down": "wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"
    },
    "custom/battery": {
      "return-type": "json",
      ${fromStats "battery" 5}
    },
  '';
  # custom/screencast: a VM sees a window or screen (dom0/screencast.nix),
  # one instance of nox-screencast-<vm>@ per share
  screencast = pkgs.writeShellScript "waybar-screencast" ''
    vms=$(systemctl --user list-units --plain --no-legend --state=active 'nox-screencast-*@*.service' |
      sed -n 's/^nox-screencast-\(.*\)@.*/\1/p' | sort -u | paste -sd " ")
    if [ -n "$vms" ]; then
      echo "{\"text\": \"󰹑 $vms\", \"class\": \"on\", \"tooltip\": \"$vms sees a window or screen: click to stop\"}"
    else
      echo "{\"text\": \"\"}"
    fi
  '';
in
{
  # Off in dom0 when the GUI domain runs the desktop (nox.desktop.enable)
  config = lib.mkIf config.nox.desktop.enable {
    environment.systemPackages = with pkgs; [
      waybar # system bar
    ];

    environment.etc = {
      "xdg/waybar/style.css" = {
        text = ''
          /* Colors from desktop/theme.nix */
          @define-color bar-bg alpha(${theme.color.shadow}, ${toString theme.opacity.bar});
          @define-color main-bg alpha(${theme.color.bg}, ${toString theme.opacity.surface});
          @define-color main-fg ${theme.color.fg};
          @define-color wb-act-bg ${theme.color.accent};
          @define-color wb-act-fg ${theme.color.fgActive};
          @define-color wb-hvr-bg ${theme.color.accent2};
          @define-color popup-bg ${theme.color.bgDark};
          @define-color popup-br ${theme.color.border};
          @define-color urgent ${theme.color.urgent};
          @define-color warn ${theme.color.warn};
          @define-color ok ${theme.color.ok};
          @define-color muted ${theme.color.muted};

          * {
            font-family: "${theme.font.family}", "Symbols Nerd Font";
            font-size: ${toString theme.font.barSize}px;
            font-weight: 500;
            border-radius: ${toString theme.radiusInner}px;
            min-height: 0;
          }

          window#waybar {
            background-color: @bar-bg;
            color: @main-fg;
            border-radius: ${toString theme.radius}px;
          }

          window#waybar.hidden {
            opacity: 0.0;
          }

          #workspaces {
            margin: 0 4px;
          }

          #workspaces button {
            padding: 0 8px;
            margin: 0 2px;
            background-color: alpha(@main-fg, 0.10);
            color: @main-fg;
            border-radius: ${toString theme.radiusInner}px;
            transition: background-color 0.2s ease, color 0.2s ease;
          }

          #workspaces button.active,
          #workspaces button.focused {
            background: linear-gradient(135deg, @wb-hvr-bg, @wb-act-bg);
            color: @wb-act-fg;
          }

          #workspaces button.urgent {
            background-color: @urgent;
            color: @main-bg;
          }

          #clock,
          #battery,
          #pulseaudio,
          #custom-xen-mem,
          #custom-xen-cpu,
          #backlight,
          #tray,
          #custom-bluetooth,
          #custom-vm-mic,
          #custom-screencast,
          #custom-swaync,
          #custom-cputemp,
          #custom-backlight,
          #custom-volume,
          #custom-battery {
            padding: 0 10px;
            margin: 0 1px;
            background-color: @main-bg;
            color: @main-fg;
            border-radius: ${toString theme.radiusInner}px;
          }

          #tray menu {
            background-color: @popup-bg;
            color: @main-fg;
            border-radius: ${toString theme.radiusInner}px;
            border: 1px solid @popup-br;
          }

          #battery.charging,
          #battery.plugged,
          #custom-battery.charging {
            color: @ok;
          }

          #battery.warning,
          #custom-battery.warning {
            color: @warn;
          }

          #battery.critical,
          #custom-battery.critical {
            color: @urgent;
          }

          #pulseaudio.muted,
          #custom-volume.muted {
            color: @muted;
          }

          /* the VMs may record (nox mic on) */
          #custom-vm-mic.on {
            color: @urgent;
          }
          #custom-screencast.on {
            color: @urgent;
          }

          tooltip {
            background: @popup-bg;
            color: @main-fg;
            border-radius: ${toString theme.radiusInner}px;
            border: 1px solid @popup-br;
          }

          tooltip label {
            padding: 4px 8px;
          }
        '';
      };

      # CPU-Temp-Script
      "xdg/waybar/scripts/cputemp.sh" = {
        text = status.cputemp;
        mode = "0755";
      };

      # Battery notification script
      "xdg/waybar/scripts/battery-notify.sh" = {
        text = ''
          #!/usr/bin/env bash

          bat_dir=""
          for candidate in /sys/class/power_supply/BAT*; do
            if [[ -r "$candidate/capacity" && -r "$candidate/status" ]]; then
              bat_dir="$candidate"
              break
            fi
          done

          [[ -n "$bat_dir" ]] || exit 0

          capacity=$(<"$bat_dir/capacity")
          status=$(<"$bat_dir/status")

          # Exit if not discharging
          if [[ "$status" != "Discharging" ]]; then
            exit 0
          fi

          if [[ "$capacity" -le 20 ]]; then
            notify-send -u critical "Battery critical" "Battery level is $capacity%. Please plug in."
          elif [[ "$capacity" -le 40 ]]; then
            notify-send -u normal "Battery low" "Battery level is $capacity%."
          fi
        '';
        mode = "0755";
      };

      "xdg/waybar/config.jsonc" = {
        text = ''
          {
            // Global bar options
            "layer": "top",
            "position": "top",
            "height": 28,
            "margin-left": 8,
            "margin-right": 8,
            "margin-top": 4,
            "spacing": 6,
            "reload_style_on_change": true,

            // Layout without external JSONC modules/includes
            "modules-left": [
              ${lib.optionalString (ws != null) ''"${ws.module}"''}
            ],
            "modules-center": [
              "custom/xen-mem",
              "custom/xen-cpu",
              "custom/cputemp",
              "clock"
            ],
            "modules-right": [
              "${if hostBacklight then "custom/backlight" else "backlight"}",
              "tray",
              ${lib.optionalString (!host) "\"custom/bluetooth\","}
              "${if host then "custom/volume" else "pulseaudio"}",
              "custom/vm-mic",
              ${lib.optionalString (!host) "\"custom/screencast\","}
              "${if host then "custom/battery" else "battery"}",
              "custom/swaync",
            ],

            // Workspaces instead of one icon per window (nox.desktop.waybar.workspaces)
            ${lib.optionalString (ws != null) ''"${ws.module}": ${builtins.toJSON ws.settings},''}

            "clock": {
              "format": "{:%H:%M   %a, %d.%m.%y}",
              "format-alt": "{:%H:%M}",
              "tooltip-format": "<tt><small>{calendar}</small></tt>",
              "calendar": {
                "mode"          : "year",
                "mode-mon-col"  : 3,
                "weeks-pos"     : "right",
                "on-scroll"     : 1,
                "on-click-right": "mode",
                "format": {
                  "months":     "<span color='${theme.color.accent}'><b>{}</b></span>",
                  "days":       "<span color='${theme.color.fg}'><b>{}</b></span>",
                  "weeks":      "<span color='${theme.color.fgActive}'><b>W{}</b></span>",
                  "weekdays":   "<span color='${theme.color.warn}'><b>{}</b></span>",
                  "today":      "<span color='${theme.color.urgent}'><b><u>{}</u></b></span>"
                }
              },
              "actions": {
                "on-click-right": "mode",
                "on-click-forward": "tz_up",
                "on-click-backward": "tz_down",
                "on-scroll-up": "shift_up",
                "on-scroll-down": "shift_down"
              }
            },

            // Whole machine (all Xen domains), from the xen-stats service in dom0
            "custom/xen-mem": {
              "format": " {}",
              "return-type": "json",
              ${fromStats "mem" 5}
            },

            "custom/xen-cpu": {
              "format": " {}",
              "return-type": "json",
              ${fromStats "cpu" 5}
            },

            "backlight": {
              "format": " {percent}%",
              "on-scroll-up": "brightnessctl set +5%",
              "on-scroll-down": "brightnessctl set 5%-"
            },

            "pulseaudio": {
              "format": "{icon} {volume}%",
              "format-muted": " mute",
              "on-click": "pavucontrol",
              "scroll-step": 5,
              "format-icons": {
                "default": ["", "", ""]
              }
            },

            // Mic volume and whether the VMs may record (nox mic, NoX dom0/vm-audio.nix); click: off, scroll: volume
            "custom/vm-mic": {
              "return-type": "json",
              ${if host then fromStats "mic" 3 else ''"exec": "${vmMic}", "interval": 3''},
              "on-click": "nox mic off",
              "on-scroll-up": "wpctl set-volume -l 1 @DEFAULT_AUDIO_SOURCE@ 5%+",
              "on-scroll-down": "wpctl set-volume @DEFAULT_AUDIO_SOURCE@ 5%-"
            },

            // A VM sees a window or screen (NoX dom0/screencast.nix); click: stop sharing
            "custom/screencast": {
              "return-type": "json",
              "exec": "${screencast}",
              "interval": 2,
              "on-click": "systemctl --user stop 'nox-screencast-*@*.service'"
            },

            "battery": {
              "states": {
                "good": 80,
                "warning": 40,
                "critical": 20
              },
              "format": "{icon} {capacity}%",
              "format-charging": " {capacity}%",
              "format-plugged": " {capacity}%",
              "format-alt": "{time} remaining",
              "interval": 30,
              "tooltip": true,
              "format-icons": ["", "", "", "", ""],
              "events": {
                "on-discharging-warning": "/etc/xdg/waybar/scripts/battery-notify.sh",
                "on-discharging-critical": "/etc/xdg/waybar/scripts/battery-notify.sh"
              }
            },

            "tray": {
              "icon-size": 16,
              "spacing": 8
            },

            "custom/bluetooth": {
              "format": "",
              "tooltip": false,
              "exec": "echo ",
              "interval": 3600,
              "on-click": "bt-manager"
            },


            "custom/swaync": {
              "format": "",
              "tooltip": "Notifications",
              "on-click": "swaync-client -t"
            },

            "custom/cputemp": {
              "format": " {}",
              "tooltip": true,
              ${
                if host then fromStats "temp" 5 else ''"exec": "/etc/xdg/waybar/scripts/cputemp.sh", "interval": 5''
              },
            },${lib.optionalString host hostModules}
          }
        '';
      };
    };

    # waybar as a user service of the graphical session (niri), not niri's
    # spawn-at-startup: `systemctl --user restart waybar` reloads it, and it
    # comes back after a crash
    systemd.user.services.waybar = {
      description = "Waybar (status bar)";
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      wantedBy = [ "graphical-session.target" ];
      # The modules' on-click/on-scroll commands (brightnessctl,
      # swaync-client, pavucontrol, bt-manager) come from the system profile;
      # a NixOS unit's PATH would only hold coreutils & co.
      path = [
        "/run/wrappers"
        "/run/current-system/sw"
      ];
      serviceConfig = {
        ExecStart = "${pkgs.waybar}/bin/waybar";
        Restart = "on-failure";
        RestartSec = 1;
      };
    };
  };
}
