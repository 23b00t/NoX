# vm-clip: clipboard between domains (Qubes model), from dom0/tools/vm-gui.nix.
# dom0 runs it with `nox-rpc --dom0`, the GUI domain (vms/sys-gui) with
# `nox-rpc` through dom0's broker; "dom0" is the domain running it.
{
  lib,
  pkgs,
  vmRegistry,
  rpc,
}:
let
  # Clipboard between domains (Qubes model): each VM keeps its own clipboard
  # (wprsd without selection sync, vms/modules/wprs.nix). `copy` takes the
  # text clipboard of the focused window's domain into a store in dom0,
  # `paste` hands it to the focused window's domain and empties the store;
  # `put` stores stdin from dom0 itself (emoji/glyph pickers, also into
  # dom0's clipboard).
  # Rules from the registry (`clipboard`, default allow); dom0 is `ask`:
  # copying out of dom0 asks, pasting into it and `put` don't. Notifications
  # never show content
  clipPolicy = vm: vm.clipboard or "allow";
  clipCases = lib.concatMapStrings (vm: "    ${vm.name}) echo ${clipPolicy vm} ;;\n") (
    vmRegistry.vms ++ vmRegistry.imageDomains
  );

in
pkgs.writeShellScriptBin "vm-clip" ''
  set -eu
  # The VM's fixed service `clip` (nox-rpc, only dom0 calls)
  clip_get() {
    printf 'get\n' | timeout 20 ${rpc} clip "$1"
  }
  clip_set() {
    { printf 'set\n'; cat; } | timeout 20 ${rpc} clip "$1" >/dev/null
  }
  notify() {
    ${pkgs.libnotify}/bin/notify-send -a vm-clip "Clipboard" "$1" || true
  }
  fail() {
    notify "$1"
    echo "vm-clip: $1" >&2
    exit 1
  }

  # Domain of the focused window: VM windows belong to dom0's wprsc for
  # that VM (vm-gui), everything else is dom0. Without the compositor
  # hook (nox-wm focused-window) nothing is copied
  focused_domain() {
    local w pid args dom
    w="$(nox-wm focused-window)" || fail "No compositor hook for the focused window (nox.desktop.wm.focusedWindow)"
    pid="$(cut -f2 <<<"$w")"
    [ -n "$pid" ] || fail "No focused window"
    args="$(tr '\0' '\n' <"/proc/$pid/cmdline")" || fail "Window process $pid not found"
    case "$args" in
      */wprsc*)
        dom="$(sed -n 's|^--socket=/run/nox-relay/\(.*\)-wprs\.sock$|\1|p' <<<"$args")"
        [ -n "$dom" ] || fail "Unknown VM of the window (wprsc without nox-relay)"
        ;;
      *) dom=dom0 ;;
    esac
    echo "$dom"
  }

  policy() {
    case "$1" in
      dom0) echo ask ;;
  ${clipCases}
      *) echo deny ;;
    esac
  }

  store="''${XDG_RUNTIME_DIR:?}/vm-clip"
  umask 077
  mkdir -p "$store"

  case "''${1:-}" in
    copy)
      src="$(focused_domain)"
      case "$(policy "$src")" in
        deny) fail "$src is blocked for the clipboard" ;;
        ask)
          answer="$(printf 'No\nYes\n' | rofi -dmenu -i -no-custom \
            -p "Copy the clipboard of $src?" \
            -theme /etc/xdg/rofi/config.rasi)" || answer=""
          [ "$answer" = Yes ] || fail "Copy from $src cancelled"
          ;;
      esac
      if [ "$src" = dom0 ]; then
        ${pkgs.wl-clipboard}/bin/wl-paste --no-newline --type text >"$store/new" 2>/dev/null \
          || { rm -f "$store/new"; fail "dom0: no text in the clipboard"; }
      else
        clip_get "$src" >"$store/new" 2>/dev/null \
          || { rm -f "$store/new"; fail "$src: no text in the clipboard"; }
      fi
      mv "$store/new" "$store/data"
      echo "$src" >"$store/source"
      notify "Copied from $src ($(wc -c <"$store/data") bytes), paste with Mod+Alt+V"
      ;;
    paste)
      [ -f "$store/data" ] || fail "Store empty, copy with Mod+Alt+C first"
      dst="$(focused_domain)"
      [ "$(policy "$dst")" != deny ] || fail "$dst is blocked for the clipboard"
      src="$(cat "$store/source")"
      size="$(wc -c <"$store/data")"
      if [ "$dst" = dom0 ]; then
        # wl-copy forks and keeps serving the selection
        ${pkgs.wl-clipboard}/bin/wl-copy --type text/plain <"$store/data" >/dev/null 2>&1
      else
        clip_set "$dst" <"$store/data" || fail "Paste into $dst failed"
      fi
      rm -f "$store/data" "$store/source"
      notify "$src → $dst ($size bytes), paste with Ctrl+V"
      ;;
    put)
      # Text from dom0 itself (the emoji/glyph pickers): into the store
      # and dom0's clipboard; nothing chosen = nothing to do
      cat >"$store/new"
      [ -s "$store/new" ] || { rm -f "$store/new"; exit 0; }
      mv "$store/new" "$store/data"
      echo dom0 >"$store/source"
      ${pkgs.wl-clipboard}/bin/wl-copy --type text/plain <"$store/data" >/dev/null 2>&1
      notify "Copied ($(wc -c <"$store/data") bytes), paste with Mod+Alt+V (VM) or Ctrl+V (dom0)"
      ;;
    *)
      echo "usage: vm-clip copy|paste|put" >&2
      exit 2
      ;;
  esac
''
