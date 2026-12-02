# nox-rpcd's question (ask/warn) as a rofi dialog in the session: args
# service source target ask|warn, for a copy also entries bytes names…
# (from the sender, so escaped). warn: allowed only by typing the target's
# name. No answer within 30 s = deny. dom0 (xen-dom0.nix askCommand) and,
# with the GUI domain, sys-gui (its gui-ask service) show it
{ pkgs, theme }:
pkgs.writeShellScript "nox-ask" ''
  XDG_RUNTIME_DIR="/run/user/$(id -u)"
  export XDG_RUNTIME_DIR
  for s in "$XDG_RUNTIME_DIR"/wayland-*; do
    case "$s" in *.lock) continue ;; esac
    [ -S "$s" ] && export WAYLAND_DISPLAY="''${s##*/}" && break
  done
  esc() { ${pkgs.gnused}/bin/sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
  service="$1" source="$2" target="$3" mode="$4"
  shift 4
  msg="<b>$source</b> → <b>$target</b>: $service"
  if [ "$service" = copy ] && [ $# -ge 2 ]; then
    msg="$msg"$'\n'"$1 entries, $(${pkgs.coreutils}/bin/numfmt --to=iec "$2")B"
    shift 2
    for n in "$@"; do
      msg="$msg"$'\n'"  $(printf '%s' "$n" | esc)"
    done
  fi
  # The launcher theme has no message box: add one above the choices
  rofi() {
    timeout 30 ${pkgs.rofi}/bin/rofi -dmenu -theme /etc/xdg/rofi/config.rasi \
      -theme-str 'mainbox { children: [ "inputbar", "message", "listview" ]; }
        message { padding: 10px 14px; background-color: @main-bg; }
        textbox { horizontal-align: 0; background-color: @main-bg; text-color: @main-fg; }
        listview { lines: 2; }' \
      "$@"
  }
  if [ "$mode" = warn ]; then
    msg="<span foreground='${theme.color.urgent}'><b>$target is protected.</b></span>"$'\n'"$msg"$'\n'"Type <b>$target</b> to allow."
    answer="$(rofi -p "$target?" -mesg "$msg" </dev/null)" || exit 1
    [ "$answer" = "$target" ]
  else
    answer="$(printf 'Deny\nAllow\n' | rofi -i -no-custom -p "$service?" -mesg "$msg")" || exit 1
    [ "$answer" = Allow ]
  fi
''
