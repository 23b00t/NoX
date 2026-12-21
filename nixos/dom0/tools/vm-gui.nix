# vm-gui (v2.8.4): GUI apps from Xen VMs over vchan. dom0's wprsc talks to
# the VM's wprsd through nox-relay (/run/nox-relay/<vm>-wprs.sock) instead
# of an SSH tunnel; one wprsc per VM. The app is started by RPC (stage C3,
# `nox-rpc --dom0 app <vm>`, handler in vms/modules/vchan-relay.nix, image
# domains: modules/xen-image-domains.nix). nox run uses vm-gui for Xen
# guests with wprs over the relay.
{
  lib,
  pkgs,
  vmRegistry,
  ...
}:
let
  # nox.theme.cursor: wprsc draws the VMs' shape cursors with it, set
  # here instead of inherited (a caller started before niri knew the theme
  # passed XCURSOR_THEME=default)
  inherit
    (import ../../desktop/theme.nix {
      inherit lib;
      inherit (vmRegistry) theme;
    })
    cursor
    ;

  # Sandbox of dom0's wprsc (user unit wprsc@<vm>, xen-migration.md night
  # run 2026-10-21): no network (own namespace, only AF_UNIX), no home, no
  # /run except the system profile (icons), the compositor socket, its own
  # relay socket and its runtime dir (bound per call in start_wprsc), so no
  # session or system bus, no user manager, no other VM's relay sockets; own
  # PID namespace, no capabilities, seccomp, 1 GB at most (no swap). PID 1 in its
  # namespace ignores SIGTERM: stopped with SIGKILL (it keeps no state).
  # Tried: ProcSubset=pid together with PrivatePIDs makes wprsc
  # panic, so it is left out
  wprscSandbox = lib.concatMapStringsSep " " (p: "-p ${p}") [
    "PrivateUsers=yes"
    "PrivateNetwork=yes"
    "RestrictAddressFamilies=AF_UNIX"
    "ProtectHome=tmpfs"
    "ProtectSystem=strict"
    "PrivateTmp=yes"
    "PrivateDevices=yes"
    "PrivatePIDs=yes"
    "TemporaryFileSystem=/run:ro"
    "BindReadOnlyPaths=/run/current-system"
    "NoNewPrivileges=yes"
    "CapabilityBoundingSet="
    "SystemCallFilter=@system-service"
    # wprsc forbids itself the grant ioctls (wprs xen_shm), only narrows it
    "SystemCallFilter=seccomp"
    "SystemCallFilter=~@privileged"
    "SystemCallArchitectures=native"
    "RestrictNamespaces=yes"
    "RestrictSUIDSGID=yes"
    "LockPersonality=yes"
    "MemoryDenyWriteExecute=yes"
    "ProtectProc=invisible"
    "ProtectClock=yes"
    "ProtectKernelTunables=yes"
    "ProtectKernelModules=yes"
    "ProtectControlGroups=yes"
    "MemoryMax=1G"
    # without it, it swaps instead of being killed (3.8 GB swap in the test)
    "MemorySwapMax=0"
    # 14-18 threads seen (2026-12-02)
    "TasksMax=64"
    "KillSignal=SIGKILL"
  ];

  # wprsc reaches the compositor only through a restricted socket
  # (security-context-v1, nox-wl-sandbox): niri hides data control, layer
  # shell, virtual keyboard/pointer, screencopy, foreign toplevel, output
  # management and input method from it. One helper per VM (user unit
  # nox-wl@<vm>, same sandbox as wprsc, but its own PID namespace is
  # needless); it lives until the compositor goes away and serves every
  # wprsc of that VM
  wlSandbox = pkgs.callPackage ../../../nix/nox-wl-sandbox.nix { };
  helperSandbox = lib.concatMapStringsSep " " (p: "-p ${p}") [
    "PrivateUsers=yes"
    "PrivateNetwork=yes"
    "RestrictAddressFamilies=AF_UNIX"
    "ProtectHome=tmpfs"
    "ProtectSystem=strict"
    "PrivateTmp=yes"
    "PrivateDevices=yes"
    "TemporaryFileSystem=/run:ro"
    "NoNewPrivileges=yes"
    "CapabilityBoundingSet="
    "SystemCallFilter=@system-service"
    "SystemCallFilter=~@privileged"
    "SystemCallArchitectures=native"
    "RestrictNamespaces=yes"
    "RestrictSUIDSGID=yes"
    "LockPersonality=yes"
    "MemoryDenyWriteExecute=yes"
    "ProtectProc=invisible"
    "ProtectClock=yes"
    "ProtectKernelTunables=yes"
    "ProtectKernelModules=yes"
    "ProtectControlGroups=yes"
    "MemoryMax=64M"
    "TasksMax=4"
  ];

  vmCases = lib.concatMapStrings (
    vm:
    "  ${vm.name}${
        lib.optionalString ((vm.short or null) != null && vm.short != vm.name) "|${vm.short}"
      }) VM=${vm.name} ;;\n"
  ) (vmRegistry.vms ++ vmRegistry.imageDomains);

  vmGui = pkgs.writeShellScriptBin "vm-gui" ''
    set -eu
    if [ $# -lt 2 ]; then
      echo "usage: vm-gui <vm|short> <command> [args...]" >&2
      exit 2
    fi
    case "$1" in
    ${vmCases}
      *) echo "vm-gui: unknown VM: $1" >&2; exit 2 ;;
    esac
    shift

    fail() {
      echo "vm-gui: $1" >&2
      ${pkgs.libnotify}/bin/notify-send "vm-gui: $VM" "$1" || true
      exit 1
    }

    # The relay sockets appear once the VM's domain exists (VM just started)
    sock="/run/nox-relay/$VM-wprs.sock"
    rpc="/run/nox-relay/$VM-rpc-in.sock"
    for _ in $(seq 60); do
      [ -S "$sock" ] && break
      sleep 1
    done
    [ -S "$sock" ] || fail "$sock missing (does $VM run wprsd, is nox-relay-$VM up?)"

    run="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    unit="wprsc@$VM"
    # Pixels through grant-shared memory (registry `wprsSharedMemory`): the
    # relay's grant broker for this VM, if it has one
    grants="/run/nox-relay/$VM-grants.sock"
    grantBind=()
    grantArg=()
    if [ -S "$grants" ]; then
      grantBind=(-p BindReadOnlyPaths="$grants")
      grantArg=(--xen-grant-socket="$grants")
    fi
    case "''${WAYLAND_DISPLAY:-wayland-0}" in
      /*) wayland="$WAYLAND_DISPLAY" ;;
      *) wayland="$run/''${WAYLAND_DISPLAY:-wayland-0}" ;;
    esac
    # Locked: apps started together (niri spawn-at-startup) each saw no
    # wprsc and started their own (three for chat, 2026-10-15).
    # wprsc must not inherit the lock fd, it would hold the lock forever.
    # The app answer comes before wprsd listens at boot: the VM refuses the
    # stream and wprsc exits at once (a VM's foot missing for 3 min,
    # 2026-10-19), so start it again until it stays up.
    # wprsc runs as the user unit wprsc@<vm> (transient, gone when it ends;
    # log: journalctl --user -u wprsc@<vm>) in a sandbox: it parses what
    # the VM sends, so a hole in it must not reach dom0 (sandbox: let block
    # above)
    # The restricted compositor socket of this VM (see wlSandbox above)
    wlunit="nox-wl@$VM"
    wlsock="$run/nox-wl/$VM/wayland.sock"
    start_wl() {
      if ! systemctl --user is-active --quiet "$wlunit"; then
        systemctl --user reset-failed "$wlunit" 2>/dev/null || true
        systemd-run --user --quiet --collect --unit="$wlunit" \
          ${helperSandbox} \
          -p BindReadOnlyPaths="$wayland" \
          -p RuntimeDirectory="nox-wl/$VM" -p BindPaths="$run/nox-wl/$VM" \
          -E WAYLAND_DISPLAY="$wayland" -E XDG_RUNTIME_DIR="$run" \
          ${wlSandbox}/bin/nox-wl-sandbox --socket "$wlsock" --vm "$VM" \
          9>&- || true
      fi
      for _ in $(seq 50); do
        [ -S "$wlsock" ] && return 0
        sleep 0.1
      done
      fail "restricted Wayland socket missing ($wlsock, journalctl --user -u $wlunit)"
    }

    start_wprsc() {
      (
        ${pkgs.util-linux}/bin/flock 9
        for _ in $(seq 30); do
          systemctl --user is-active --quiet "$unit" && break
          start_wl
          # App id prefix: niri's border rule per trust label matches it
          # (home/desktop/niri.nix `labelRules`), the title prefix shows the VM.
          # Fullscreen only via niri's keybinding, never on the app's request
          systemd-run --user --quiet --collect --unit="$unit" \
            ${wprscSandbox} \
            -p BindReadOnlyPaths="$wlsock" -p BindReadOnlyPaths="$sock" \
            "''${grantBind[@]}" \
            -p RuntimeDirectory="wprsc/$VM" -p BindPaths="$run/wprsc/$VM" \
            -E WAYLAND_DISPLAY="$wlsock" -E XDG_RUNTIME_DIR="$run" \
            -E XCURSOR_THEME=${lib.escapeShellArg cursor.name} \
            -E XCURSOR_SIZE=${toString cursor.size} \
            -E XCURSOR_PATH=/run/current-system/sw/share/icons \
            ${pkgs.wprs}/bin/wprsc --socket="$sock" \
            --control-socket="$run/wprsc/$VM/ctrl.sock" \
            --title-prefix="[$VM] " --app-id-prefix="[$VM] " --deny-fullscreen true "''${grantArg[@]}" \
            9>&- || true
          sleep 1
        done
      ) 9>"$run/wprsc-$VM.lock"
    }

    # Same environment the wprs launcher sets for remote apps; over RPC the
    # VM sets it (apps.environment), only the cursor size comes from here
    cursor="XCURSOR_SIZE=${toString cursor.size}"
    [ -S "$rpc" ] || fail "$rpc missing (is nox-relay-$VM up?)"
    # wprsc first: an app that comes up before any wprsc is attached gets no
    # output from wprsd and ends (the first app after a VM boot never showed
    # with the sandboxed wprsc, which takes longer to start; 2026-10-22).
    # At boot wprsd may not listen yet: start_wprsc retries, and runs again
    # after the app start in case the boot took longer than its tries
    start_wprsc
    # Retry while the VM is still booting (the relay drops the call
    # without an answer); the handler answers "ok: ..." or "error: ...".
    # One token for all tries: a retry after a lost answer doesn't start
    # the app twice (NoX startApp; older handlers just get one more variable).
    # A caller may choose the token (environment NOX_APP_TOKEN, 8-32 hex
    # chars): the VM runs the app as the unit nox-app-<token> and refuses a
    # second start while that unit lives, so a fixed token per login window
    # is the dedup (desktop/session.nix, desktop/niri.nix). The VM's answer
    # line goes to stdout: "ok: started <cmd>" or "ok: already started"
    # (exit status 0 in both cases; errors: exit 1, message on stderr)
    token="''${NOX_APP_TOKEN:-}"
    [[ "$token" =~ ^[0-9a-f]{8,32}$ ]] ||
      token="$(${pkgs.coreutils}/bin/od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
    answer=""
    for _ in $(seq 60); do
      answer="$(printf '%s\0' env "NOX_APP_TOKEN=$token" "$cursor" "$@" | nox-rpc --dom0 app "$VM" 2>/dev/null)" || true
      [ -n "$answer" ] && break
      sleep 1
    done
    [[ "$answer" == ok* ]] || fail "start of $1 failed: ''${answer:-no answer}"
    start_wprsc
    echo "$answer"
  '';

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

  vmClip = pkgs.writeShellScriptBin "vm-clip" ''
    set -eu
    # The VM's fixed service `clip` (nox-rpc, only dom0 calls)
    clip_get() {
      printf 'get\n' | timeout 20 nox-rpc --dom0 clip "$1"
    }
    clip_set() {
      { printf 'set\n'; cat; } | timeout 20 nox-rpc --dom0 clip "$1" >/dev/null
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

    # A clipboard as text, at most 16 MiB: a VM could stream without end
    # into dom0's runtime dir (tmpfs)
    cap=16777216
    get_capped() {
      local rc=0
      (
        set -o pipefail
        "$@" 2>/dev/null | head -c $((cap + 1)) >"$store/new"
      ) || rc=$?
      if [ "$(wc -c <"$store/new")" -gt "$cap" ]; then
        rm -f "$store/new"
        fail "$src: clipboard larger than 16 MiB, not copied"
      fi
      return "$rc"
    }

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
          get_capped ${pkgs.wl-clipboard}/bin/wl-paste --no-newline --type text \
            || { rm -f "$store/new"; fail "dom0: no text in the clipboard"; }
        else
          get_capped clip_get "$src" \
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
  '';
in
{
  environment.systemPackages = [
    vmGui
    vmClip
  ];
}
