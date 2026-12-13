# Links from the VMs (registry `links`, nox.links; VM side:
# vms/modules/open-links.nix): one user socket per VM that hands its links
# on (/run/user/1000/nox-open-url/<vm>.sock, served to the relay in
# xen-dom0.nix), one service instance per link. It takes one line, an
# http(s) URL without blanks or control characters, at most 8 KiB. When
# the target has a disposable, a rofi menu asks where: the target
# (preselected, `nox run <vm> …`, which starts the VM if it is down) or
# its disposable (`nox disp --from <vm> …`, which boots it on the first
# link); Esc or 30 s without a choice opens it nowhere. One menu at a time.
# Only VMs with `links` have the socket: the policy is that the service
# exists. The URL is one argument, never shell code.
{
  lib,
  pkgs,
  config,
  vmRegistry,
  ...
}:
let
  inherit (vmRegistry) links;
  # The VM side needs wprs (the target's windows come over wprs anyway)
  hasWprs = name: config.microvm.vms.${name}.config.config.systemd.user.services ? wprsd;
  vms = lib.optionals (links != null) (
    map (v: v.name) (
      builtins.filter (
        v: (v.links or false) && config.microvm.vms ? ${v.name} && hasWprs v.name
      ) vmRegistry.vms
    )
  );

  # The target's disposable, when this machine has it
  disp =
    if links != null && links.disposable != null && config.microvm.vms ? ${links.disposable} then
      links.disposable
    else
      null;
  # `nox run <vm> <app…>` / `nox disp --from <vm> <app…>`, the URL last
  runOpen = lib.optionals (links != null) (
    [
      "run"
      links.vm
    ]
    ++ links.app
  );
  dispOpen = lib.optionals (links != null) (
    [
      "disp"
      "--from"
      links.vm
    ]
    ++ links.app
  );
  dispEntry = "${toString disp} (disposable)";

  # Where to open it: prints `run`, `disp` or nothing (Esc, no choice in
  # 30 s). The launcher theme has no message box: one above the choices,
  # as in nox-rpc's copy dialog (xen-dom0.nix)
  ask = pkgs.writeShellScript "nox-open-url-ask" ''
    set -u
    source="$1" url="$2"
    esc() { ${pkgs.gnused}/bin/sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
    shown="$(printf '%s' "$url" | head -c 200 | esc)"
    [ "''${#url}" -gt 200 ] && shown="$shown…"
    answer="$(printf '%s\n%s\n' ${
      lib.escapeShellArgs [
        links.vm
        dispEntry
      ]
    } |
      timeout 30 ${pkgs.rofi}/bin/rofi -pid "$XDG_RUNTIME_DIR/nox-open-url/rofi.pid" \
        -dmenu -i -no-custom -selected-row 0 -p "open in?" \
        -mesg "<b>$source</b>: link"$'\n'"$shown" \
        -theme /etc/xdg/rofi/config.rasi \
        -theme-str 'mainbox { children: [ "inputbar", "message", "listview" ]; }
          message { padding: 10px 14px; background-color: @main-bg; }
          textbox { horizontal-align: 0; background-color: @main-bg; text-color: @main-fg; }
          listview { lines: 2; }')" || exit 0
    case "$answer" in
      ${lib.escapeShellArg links.vm}) echo run ;;
      ${lib.escapeShellArg dispEntry}) echo disp ;;
    esac
  '';

  serve = pkgs.writeShellScript "nox-open-url-serve" ''
    set -u
    export LC_ALL=C
    source="$1"
    # dom0's session (nox run's notifications, vm-gui's wprsc)
    if [ -z "''${WAYLAND_DISPLAY:-}" ]; then
      for s in "$XDG_RUNTIME_DIR"/wayland-*; do
        case "$s" in *.lock) continue ;; esac
        [ -S "$s" ] && export WAYLAND_DISPLAY="''${s##*/}" && break
      done
    fi
    url=""
    IFS= read -r -t 10 -n 8193 url || [ -n "$url" ] || {
      echo "error: no link"
      exit 1
    }
    if [ "''${#url}" -gt 8192 ] || ! [[ "$url" =~ ^[Hh][Tt][Tt][Pp][Ss]?://[^[:space:][:cntrl:]]+$ ]]; then
      echo "error: not an http(s) link"
      echo "nox-open-url: refused a link from $source" >&2
      exit 1
    fi
    ${
      if disp == null then
        ''
          open=(${lib.escapeShellArgs runOpen}) where=${links.vm}
        ''
      else
        ''
          # One menu at a time: the next link waits for it
          exec 9>"$XDG_RUNTIME_DIR/nox-open-url/menu.lock"
          flock -w 150 9 || {
            echo "error: dom0 is busy with other links"
            exit 1
          }
          case "$(${ask} "$source" "$url")" in
            run) open=(${lib.escapeShellArgs runOpen}) where=${links.vm} ;;
            disp) open=(${lib.escapeShellArgs dispOpen}) where=${toString disp} ;;
            *)
              echo "nox-open-url: $source: not opened (no choice)" >&2
              echo "cancelled"
              exit 0
              ;;
          esac
          flock -u 9
        ''
    }
    echo "nox-open-url: $source -> $where" >&2
    # The details stay in dom0's journal: the source VM learns nothing about
    # the target or dom0 (free memory, the target's errors)
    if out="$(nox "''${open[@]}" "$url" </dev/null 2>&1)"; then
      echo "ok"
    else
      printf 'nox-open-url: %s\n' "$out" >&2
      echo "error: dom0 could not open it (journalctl --user -u 'nox-open-url-*' in dom0)"
      exit 1
    fi
  '';
in
{
  config = lib.mkIf (vms != [ ]) {
    systemd.user.sockets = lib.listToAttrs (
      map (
        vm:
        lib.nameValuePair "nox-open-url-${vm}" {
          description = "Links from ${vm}";
          wantedBy = [ "sockets.target" ];
          socketConfig = {
            ListenStream = "%t/nox-open-url/${vm}.sock";
            Accept = true;
            SocketMode = "0600";
            MaxConnections = 8;
          };
        }
      ) vms
    );
    systemd.user.services = lib.listToAttrs (
      map (
        vm:
        lib.nameValuePair "nox-open-url-${vm}@" {
          description = "Link from ${vm}";
          # nox, vm-gui, systemctl; sudo for nox disp's memory check
          path = [
            "/run/wrappers"
            "/run/current-system/sw"
          ];
          serviceConfig = {
            ExecStart = "${serve} ${vm}";
            StandardInput = "socket";
            StandardOutput = "socket";
            StandardError = "journal";
            # a disposable's boot plus the app start
            RuntimeMaxSec = 300;
          };
        }
      ) vms
    );
  };
}
