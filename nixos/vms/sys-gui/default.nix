# sys-gui: the GUI domain, compromise variant (Qubes "sys-gui" with dom0
# keeping the GPU; test phase, nox.gui.domain = "sys-gui"). The whole
# desktop runs here: NoX's desktop modules (niri, waybar, swaync, rofi,
# wpaperd, swaylock, login windows) with dom0's nox.desktop settings
# (dom0/gui-domain.nix hands them over), and every VM's windows:
#
#   app VM wprsd ──vchan (relay.nix `peers`, pages granted to sys-gui)──▶
#   sys-gui wprsc ──▶ niri (nested, software rendering) ──▶ sys-gui wprsd
#   ──vchan (the usual relay)──▶ dom0 wprsc in cage, full screen, GPU
#
# So dom0 only parses sys-gui's stream, never an app VM's; a hole in wprsc
# reached by an app VM lands here, in a domain without network or user
# data. dom0 starts the desktop (`sys-gui-desktop`, nox-gui-session) and
# shows it; niri's keys are the same as in dom0 (Mod = Super, also nested).
#
# What the desktop asks of dom0 goes through fixed verbs (nox-rpc target
# `host`, dom0/gui-domain.nix), behind commands of the same name, so
# desktop/* stays as in dom0: `nox run|mic`, `wpctl` (the binds' volume
# and mic calls), `brightnessctl`. dom0's battery, backlight, temperature,
# volume and domain load come as xenstore keys (/run/xen-stats here).
{
  config,
  lib,
  pkgs,
  vmRegistry,
  ...
}:
let
  clients = builtins.filter (vm: (vm.guivm or null) == "sys-gui") vmRegistry.vms;
  names = map (vm: vm.name) clients;
  theme = import ../../desktop/theme.nix {
    inherit lib;
    inherit (vmRegistry) theme;
  };
  rpc = "${config.services.nox-rpc.package}/bin/nox-rpc";
  notify = "${pkgs.libnotify}/bin/notify-send";
  # host <service> <verb>: a verb of dom0 (dom0/gui-domain.nix)
  host = pkgs.writeShellScript "gui-host" ''
    printf '%s\n' "$2" | ${rpc} "$1" host
  '';

  # VM name or short name -> name (as dom0's nox run)
  vmCases = lib.concatMapStrings (
    vm:
    "    ${vm.name}${
          lib.optionalString ((vm.short or null) != null && vm.short != vm.name) "|${vm.short}"
        }) vm=${vm.name} ;;\n"
  ) clients;

  # `gui-run <vm> <command> [args]`: start a program in a VM (nox-rpc `app`
  # through dom0's broker; its policy allows sys-gui, the VM's handler takes
  # sys-gui like dom0), once its wprsc here is connected: an app that comes
  # before it gets no output and ends ("no monitors"). NOX_APP_TOKEN as with
  # dom0's vm-gui (login windows: started once)
  guiRun = pkgs.writeShellScriptBin "gui-run" ''
    set -u
    if [ $# -lt 2 ]; then
      echo "usage: gui-run <vm> <command> [args...]" >&2
      exit 2
    fi
    case "$1" in
    ${vmCases}
      *)
        echo "gui-run: $1 is not shown here" >&2
        ${notify} "nox run: $1" "not shown in sys-gui" || true
        exit 2
        ;;
    esac
    shift
    # Not running: dom0 starts it (gui-start), its boot takes longer
    tries=120
    case "$(${host} gui-start "$vm" 2>/dev/null)" in
      started)
        tries=360
        # As dom0's nox run (crates/nox-cli run.rs)
        ${notify} "Starting VM: $vm" "Please wait..." || true
        ;;
      running) ;;
      *) ${notify} "nox run: $vm" "dom0 did not start $vm" || true ;;
    esac
    # Connected: wprsc-<vm> made its control socket 2 s ago and still runs
    # (it ends at once without its VM; the socket goes with the unit)
    ctrl="/run/user/$(id -u)/wprsc/$vm/ctrl.sock"
    for _ in $(seq "$tries"); do
      if [ -S "$ctrl" ] && [ $(($(date +%s) - $(stat -c %Y "$ctrl" 2>/dev/null || date +%s))) -ge 2 ]; then
        break
      fi
      sleep 0.5
    done
    token="''${NOX_APP_TOKEN:-}"
    [[ "$token" =~ ^[0-9a-f]{8,32}$ ]] ||
      token="$(${pkgs.coreutils}/bin/od -An -N8 -tx1 /dev/urandom | ${pkgs.coreutils}/bin/tr -d ' \n')"
    answer=""
    # The VM may still boot (no answer yet): try again with the same token
    for _ in $(seq 60); do
      answer="$(printf '%s\0' env "NOX_APP_TOKEN=$token" "XCURSOR_SIZE=${toString theme.cursor.size}" "$@" | ${rpc} app "$vm" 2>&1)" || true
      [ -n "$answer" ] && break
      sleep 1
    done
    echo "$answer"
    if [[ "$answer" != ok* ]]; then
      ${notify} "nox run: $vm" "''${answer:-no answer}" || true
      exit 1
    fi
  '';

  # `nox <args>` from a terminal: dom0 runs it in a pty (verb gui-tty,
  # dom0/gui-domain.nix), this terminal raw in between as with ssh; the
  # window size follows (SIGWINCH -> gui-tty-ctl size), the exit code comes
  # back (gui-tty-ctl rc)
  guiTty = pkgs.writeShellScript "gui-nox-tty" ''
    set -u
    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
      ]
    }:$PATH
    id="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
    ctl() { printf '%s\n' "$*" | ${rpc} gui-tty-ctl host 2>/dev/null; }
    read -r rows cols < <(stty size)
    saved="$(stty -g)"
    trap 'stty "$saved" 2>/dev/null' EXIT
    stty raw -echo
    # The header, the arguments, then what is typed (fd 4: the terminal; an
    # explicit stdin, as a background job would get /dev/null)
    exec 4<&0
    exec 3< <(
      printf '%s %s %s %s %s\n' "$id" "$rows" "$cols" "''${TERM:-xterm-256color}" "$#"
      [ $# -eq 0 ] || printf '%s\0' "$@"
      exec cat <&4
    )
    feed=$!
    ${rpc} gui-tty host <&3 &
    call=$!
    exec 3<&- 4<&-
    trap 'read -r r c < <(stty size) && ctl size "$id" "$r" "$c" >/dev/null' WINCH
    # wait returns early for the WINCH trap: again until the call ended
    while kill -0 "$call" 2>/dev/null; do wait "$call" 2>/dev/null; done
    kill "$feed" 2>/dev/null
    stty "$saved" 2>/dev/null
    rc="$(ctl rc "$id")"
    [[ "$rc" =~ ^[0-9]+$ ]] || rc=1
    exit "$rc"
  '';

  # sys-gui's power menu (niri Mod+X): lock and log out here, power off and
  # restart dom0, so the whole machine (verb gui-power, dom0/gui-domain.nix),
  # each after a question. NOX_POWER_TEST=1: dom0 only says what it would do
  powerMenu = pkgs.writeShellScriptBin "nox-power" ''
    set -u
    rofi() {
      ${pkgs.rofi}/bin/rofi -dmenu -i -no-custom -theme /etc/xdg/rofi/config.rasi "$@"
    }
    choice="$(printf '%s\n' Lock "Log out" Restart "Power off" | rofi -p "Power")" || exit 0
    case "$choice" in
      Lock) exec swaylock -C /etc/xdg/swaylock/config ;;
      "Log out") exec niri msg action quit ;;
      Restart) verb=reboot ;;
      "Power off") verb=poweroff ;;
      *) exit 0 ;;
    esac
    # The launcher theme has no message box: one above the choices (dom0/ask.nix)
    answer="$(printf 'Cancel\n%s\n' "$choice" | rofi -p "$choice?" \
      -mesg "<b>$choice</b> the machine: dom0 and all VMs shut down" \
      -theme-str 'mainbox { children: [ "inputbar", "message", "listview" ]; }
        message { padding: 10px 14px; background-color: @main-bg; }
        textbox { horizontal-align: 0; background-color: @main-bg; text-color: @main-fg; }
        listview { lines: 2; }')" || exit 0
    [ "$answer" = "$choice" ] || exit 0
    [ -z "''${NOX_POWER_TEST:-}" ] || verb="test-$verb"
    out="$(printf '%s\n' "$verb" | ${rpc} gui-power host 2>&1)"
    case "$out" in
      ok) ;;
      *) ${notify} "$choice" "$out" || true ;;
    esac
  '';

  # The commands desktop/* calls in dom0, here as dom0's verbs
  nox = pkgs.writeShellScriptBin "nox" ''
    case "''${1:-}" in
      run)
        shift
        exec ${guiRun}/bin/gui-run "$@"
        ;;
      mic)
        exec ${host} gui-mic "''${2:-status}"
        ;;
      "")
        echo "usage: nox <command> [args...] (runs in dom0)" >&2
        exit 2
        ;;
      *)
        # In a terminal: a session in dom0 (gui-tty), as typed there (sudo's
        # password, questions, nox ssh|xen|root)
        if [ -t 0 ] && [ -t 1 ]; then
          exec ${guiTty} "$@"
        fi
        # Otherwise (a bind, a pipe) dom0 runs it as its user (verb gui-nox),
        # the output here; the last line carries the exit code
        printf '%s\0' "$@" | ${rpc} gui-nox host |
          ${pkgs.gawk}/bin/awk 'BEGIN { rc = 1 } /^\036nox-exit [0-9]+$/ { rc = $2; next } { print; fflush() } END { exit rc }'
        ;;
    esac
  '';
  wpctl = pkgs.writeShellScriptBin "wpctl" ''
    case "$*" in
      "set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+") verb=volume-up ;;
      "set-volume @DEFAULT_AUDIO_SINK@ 5%-") verb=volume-down ;;
      "set-mute @DEFAULT_AUDIO_SINK@ toggle") verb=mute ;;
      "set-mute @DEFAULT_AUDIO_SOURCE@ toggle") verb=mic-mute ;;
      "set-volume -l 1 @DEFAULT_AUDIO_SOURCE@ 5%+") verb=mic-up ;;
      "set-volume @DEFAULT_AUDIO_SOURCE@ 5%-") verb=mic-down ;;
      *)
        echo "wpctl in sys-gui: only the desktop's volume and mic calls (dom0's PipeWire)" >&2
        exit 2
        ;;
    esac
    exec ${host} gui-audio "$verb" >/dev/null
  '';
  brightnessctl = pkgs.writeShellScriptBin "brightnessctl" ''
    # The desktop's calls: `-e4 -n2 set 5%+`, `set +5%`, `set 5%-`
    last="''${!#}"
    case "$last" in
      *+*) verb=up ;;
      *-) verb=down ;;
      *)
        echo "brightnessctl in sys-gui: only up and down (dom0's backlight)" >&2
        exit 2
        ;;
    esac
    exec ${host} gui-backlight "$verb" >/dev/null
  '';

  # Lock screen: swaylock's password goes to dom0 (gui-unlock), which checks
  # it against its user; no password hash in this domain
  unlock = pkgs.writeShellScript "gui-unlock" ''
    [ "$(${pkgs.coreutils}/bin/head -c 512 | ${rpc} gui-unlock host 2>/dev/null)" = ok ]
  '';

  # In niri (spawn-at-startup): the wprsc of the VMs get niri's socket under
  # a fixed name (their sandbox hides /run/user, a unit binds only this path
  # in; niri picks wayland-<n> itself)
  sessionStart = pkgs.writeShellScript "sys-gui-session" ''
    case "$WAYLAND_DISPLAY" in
      /*) wayland="$WAYLAND_DISPLAY" ;;
      *) wayland="$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ;;
    esac
    ln -sfn "$wayland" "$XDG_RUNTIME_DIR/sys-gui-wayland"
    systemctl --user import-environment WAYLAND_DISPLAY NIRI_SOCKET XDG_CURRENT_DESKTOP
    exec systemctl --user start sys-gui-clients.target
  '';

  # Started by dom0 (nox-gui-session): niri in sys-gui's wprsd. Not as
  # niri-session: `niri --session` drops WAYLAND_DISPLAY and looks for a GPU
  # (2026-11-29). Its session units (waybar, swaync, wpaperd) come with
  # sys-gui-clients.target instead of graphical-session.target. DISPLAY is
  # wprsd's Xwayland: unset, so X11 apps in here would not bypass niri
  desktop = pkgs.writeShellScriptBin "sys-gui-desktop" ''
    unset DISPLAY
    systemctl --user unset-environment DISPLAY WAYLAND_DISPLAY NIRI_SOCKET
    export XDG_CURRENT_DESKTOP=niri
    # niri's log in the journal (-t niri; greetd keeps no output)
    ${config.systemd.package}/bin/systemd-cat -t niri ${config.programs.niri.package}/bin/niri -c /etc/niri/config.kdl || true
    systemctl --user stop sys-gui-clients.target ${lib.concatStringsSep " " sessionUnits}
  '';
  sessionUnits = [
    "waybar.service"
    "swaync.service"
    "wpaperd.service"
  ];

  # Questions of dom0's policy (dom0/gui-domain.nix askInGui): the rofi dialog
  # of dom0 (dom0/ask.nix) here
  ask = import ../../dom0/ask.nix { inherit pkgs theme; };

  # sys-gui-gpu (dom0/gui-domain.nix): an HVM with the GPU that drives the
  # panel; niri runs on its DRM device (greetd logs the user in), the
  # backlight is this domain's. Everything else as above
  gpu = vmRegistry.guiDomain == "sys-gui-gpu";
  guiDevices = vmRegistry.hardware.pci.devicePaths.gui or [ ];
  # The GPU drivers' firmware only (AMD, Intel), not all of linux-firmware
  gpuFirmware = pkgs.runCommand "gui-gpu-firmware" { } ''
    cd ${pkgs.linux-firmware}/lib/firmware
    mkdir -p $out/lib/firmware
    for f in amdgpu i915; do
      if [ -e "$f" ]; then cp -dR --no-preserve=mode --parents "$f" $out/lib/firmware/; fi
    done
  '';

  owner = "1000:100";
  grantsOf = vm: vm.wprsSharedMemory or true;
in
{
  imports = [
    ../modules/net-config.nix
    ../modules/common-config.nix
    ../../desktop
    ../../development
    # The VMs' notifications and tray apps (their bus over the gui peers)
    ../../modules/dbus-proxy.nix
    ./input.nix
  ];
  # dom0's boot splash
  # dom0's boot splash; GTK/Qt theme and foot come from the VM modules
  # (common-config, wprs.nix) as in every VM
  disabledModules = [
    ../../desktop/plymouth.nix
    ../../desktop/gtk-qt.nix
    ../../desktop/foot.nix
  ];

  options.nox.desktopEntries = lib.mkOption {
    type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
    default = { };
    description = "Launcher entries as in dom0 (dom0/tools/desktop-entries.nix): dom0 hands over its own (without the image domains, dom0/gui-domain.nix), foot.nix adds its hidden ones.";
  };

  config = {
    networking.hostName = "sys-gui-vm";

    microvm = {
      hypervisor = "xen";
      # niri, llvmpipe, waybar and one wprsc per VM; grows on demand
      # (sys-gui-gpu: PCI passthrough needs all memory at boot)
      mem = if gpu then 3072 else 2048;
      hotplugMem = if gpu then 0 else 2048;
      hotpluggedMem = 0;
      vcpu = 4;
    }
    // lib.optionalAttrs gpu {
      devices = map (path: {
        bus = "pci";
        inherit path;
      }) guiDevices;
      xen = {
        type = "hvm";
        # The emulated card is the boot VGA (the later line wins over the
        # runner's vga = "none"): with the GPU as boot VGA the guest kernel
        # reads the legacy shadow at 0xC0000, and amdgpu rejects it.
        # acpi_firmware: dom0's VFCT rewritten for this guest's PCI address
        # before each start (dom0/gui-domain.nix): an APU has no ROM BAR,
        # amdgpu takes its VBIOS from that table ("Unable to locate a BIOS
        # ROM" without it, 2026-12-01)
        extraConfig = ''
          vga = "stdvga"
          acpi_firmware = "/run/nox-gui/vfct.aml"
        '';
      };
    };

    nox.desktop = {
      enable = true;
      waybar.hostStatus = true;
      # sys-gui-gpu: the backlight is this domain's (waybar's own module)
      waybar.hostBacklight = !gpu;
      niri.settings.binds."Mod+X" = {
        _props."hotkey-overlay-title" = "Power Menu: lock, log out, restart, power off";
        spawn = [ "nox-power" ];
      };
      # The keys as in dom0: Super, also while nested in dom0's cage
      niri.settings.input = {
        "mod-key" = "Super";
        "mod-key-nested" = "Super";
      };
      niri.settings._children = [
        { "spawn-at-startup"._args = [ "${sessionStart}" ]; }
      ];
    };

    services = {
      net-config = {
        enable = true;
        index = 22;
      };
      common-config = {
        enable = true;
        withDefaultPkgs = false;
      };

      # One vchan per VM: connects to the VM's offer (its nox-relay-gui),
      # the id from dom0 (nox-gui/<vm>)
      nox-relay.peers = lib.listToAttrs (
        map (
          vm:
          lib.nameValuePair "gui-${vm.name}" {
            role = "client";
            peerKey = "nox-gui/${vm.name}";
            path = "data/nox-relay-gui";
            listen.wprs = {
              path = "/run/nox-relay/${vm.name}-wprs.sock";
              inherit owner;
            };
            grants = lib.mkIf (grantsOf vm) {
              path = "/run/nox-relay/${vm.name}-grants.sock";
              inherit owner;
            };
            serve = lib.optionalAttrs (vm.enableHostDbusForward or true) {
              dbus = "/run/user/1000/vm-session-bus.sock";
            };
          }
        ) clients
      );
      # (also set by vchan-relay.nix: sys-gui plays to sys-audio)
      nox-relay.xenPackage = lib.mkDefault config.microvm.xen.package;

      nox-rpc.guest.handlers = {
        # dom0's policy questions: args NUL-separated, answer allow|deny
        gui-ask = ''
          if [ "$source" != dom0 ]; then
            echo "error: only dom0"
            exit 1
          fi
          args=()
          while IFS= read -r -d "" a; do
            args+=("$a")
          done
          if ${ask} "''${args[@]}"; then echo allow; else echo deny; fi
        '';
        # After a VM's (re)start (dom0's nox start|restart): its tray apps or
        # login windows, run in the session (niri's environment)
        gui-autostart = ''
          if [ "$source" != dom0 ]; then
            echo "error: only dom0"
            exit 1
          fi
          read -r tool vm || exit 1
          case "$tool" in vm-tray | vm-autostart) ;; *) echo "error: unknown tool"; exit 1 ;; esac
          case " ${lib.concatStringsSep " " names} " in *" $vm "*) ;; *) echo "error: unknown vm"; exit 1 ;; esac
          export XDG_RUNTIME_DIR="/run/user/$(id -u)"
          systemd-run --user --collect --quiet -- "/run/current-system/sw/bin/$tool" "$vm" && echo ok
        '';
      };
    };

    # Software rendering (no GPU): Mesa's llvmpipe for niri
    # (sys-gui-gpu: radeonsi/iris on the passed-through GPU)
    hardware.graphics.enable = true;
    hardware.firmware = lib.mkIf gpu [ gpuFirmware ];
    # sys-gui-gpu: no DRM driver for the emulated boot VGA (stdvga above),
    # so amdgpu's card is the only one niri finds
    boot.blacklistedKernelModules = lib.mkIf gpu [ "bochs" ];

    # sys-gui-gpu: the session on the GPU, no dom0 starting it. greetd's
    # logind session gives niri the seat (DRM, the input devices of
    # gui-input) and brightnessctl the backlight
    services.greetd = lib.mkIf gpu {
      enable = true;
      settings = rec {
        initial_session = {
          command = "${desktop}/bin/sys-gui-desktop";
          user = "user";
        };
        default_session = initial_session;
      };
    };
    # greetd came before amdgpu's display (2026-12-01: session at 10.1 s,
    # amdgpu at 10.4 s): niri found no GPU and ended, or started without a
    # connector, and the desktop showed late. Up to 20 s for a connected one
    systemd.services.greetd.serviceConfig.ExecStartPre = lib.mkIf gpu [
      (pkgs.writeShellScript "sys-gui-wait-display" ''
        for _ in $(${pkgs.coreutils}/bin/seq 100); do
          for s in /sys/class/drm/card*-*/status; do
            [ "$(${pkgs.coreutils}/bin/cat "$s" 2>/dev/null)" = connected ] && exit 0
          done
          ${pkgs.coreutils}/bin/sleep 0.2
        done
        echo "no connected display after 20 s, starting anyway"
      '')
    ];
    # wprs.nix and programs.niri (graphical-desktop) both only default it
    services.pipewire.alsa.enable = false;

    # The lock screen asks dom0 (gui-unlock)
    security.pam.services.swaylock.text = ''
      auth required pam_exec.so expose_authtok quiet ${unlock}
      account required pam_permit.so
      password required pam_deny.so
      session required pam_permit.so
    '';

    # waybar's tray (GTK3) resolves the apps' icon names (nm-applet, ...) in
    # the icon theme as dom0 does (desktop/gtk-qt.nix is off here)
    environment.etc."xdg/gtk-3.0/settings.ini".text = lib.mkAfter ''
      gtk-icon-theme-name=${theme.icons.name}
    '';
    programs.dconf.profiles.user.databases = [
      { settings."org/gnome/desktop/interface".icon-theme = theme.icons.name; }
    ];

    environment.systemPackages = [
      (pkgs.tela-circle-icon-theme.override { colorVariants = [ theme.icons.variant ]; })
      desktop
      guiRun
      powerMenu
      (lib.hiPrio nox)
      # The clipboard store between the VMs (Mod+Alt+C/V, the pickers); "dom0"
      # in its rules is this domain
      (import ../../dom0/tools/vm-clip.nix {
        inherit lib pkgs vmRegistry;
        inherit rpc;
      })
      (lib.hiPrio wpctl)
      (if gpu then pkgs.brightnessctl else lib.hiPrio brightnessctl)
      (import ../../dom0/tools/explorer.nix {
        inherit pkgs;
        vmRegistry = vmRegistry // {
          vmHasFeature = f: builtins.filter (vm: builtins.elem vm.name names) (vmRegistry.vmHasFeature f);
        };
      })
    ]
    # dom0's launcher entries (Exec: nox run <vm> …, the nox above)
    ++ lib.mapAttrsToList (
      id: e:
      (if e.noDisplay or false then lib.hiPrio else lib.id) (
        pkgs.makeDesktopItem (
          {
            name = id;
            desktopName = e.name;
            inherit (e) exec;
            terminal = e.terminal or false;
            type = e.type or "Application";
            noDisplay = e.noDisplay or false;
          }
          // lib.optionalAttrs (e ? genericName) { inherit (e) genericName; }
          // lib.optionalAttrs ((e.icon or null) != null) { icon = toString e.icon; }
          // lib.optionalAttrs ((e.categories or [ ]) != [ ]) { inherit (e) categories; }
          // lib.optionalAttrs ((e.mimeType or [ ]) != [ ]) { mimeTypes = e.mimeType; }
        )
      )
    ) config.nox.desktopEntries;

    systemd = {
      tmpfiles.rules = [
        "d /run/nox-relay 0755 root root -"
        "d /run/xen-stats 0755 root root -"
      ];

      # dom0's status keys (dom0/gui-domain.nix) as waybar's files
      services.nox-gui-status = {
        description = "dom0's status for waybar (xenstore nox-gui/s-*)";
        wantedBy = [ "multi-user.target" ];
        path = [
          config.microvm.xen.package
          pkgs.coreutils
        ];
        # Watched, not polled (forks are dear here): one read per changed key
        script = ''
          home="/local/domain/$(xenstore-read domid)"
          store() {
            local k="''${1##*/s-}" v
            # -R: the value as written (otherwise non-ASCII comes \xNN-escaped)
            v="$(xenstore-read -R "$1" 2>/dev/null)" || return 0
            printf '%s\n' "$v" >"/run/xen-stats/$k.tmp" && mv "/run/xen-stats/$k.tmp" "/run/xen-stats/$k"
          }
          # The watch first (no change missed), then what is there already
          coproc watch { exec xenstore-watch "$home/nox-gui" 2>/dev/null; }
          for n in $(xenstore-list "$home/nox-gui" 2>/dev/null); do
            case "$n" in s-*) store "$home/nox-gui/$n" ;; esac
          done
          while read -r path <&"''${watch[0]}"; do
            case "$path" in */nox-gui/s-*) store "$path" ;; esac
          done
          sleep 5
        '';
        serviceConfig = {
          Restart = "always";
          RestartSec = 2;
        };
      };

      user.targets.sys-gui-clients = {
        description = "The session in sys-gui's niri: wprsc of the VMs, waybar, swaync, wpaperd";
        wants = sessionUnits;
      };

      # One wprsc per VM in niri, always connected: an app the VM starts
      # (gui-run, dom0's nox run) shows at once. Ends when the VM's side
      # goes away; starts over (the socket comes back with the relay)
      # No GPU: GTK 4 (swaync) draws with cairo instead of failing Vulkan/GL first
      user.services = {
        swaync.environment.GSK_RENDERER = "cairo";
      }
      // lib.listToAttrs (
        map (
          vm:
          lib.nameValuePair "wprsc-${vm.name}" {
            description = "wprsc for ${vm.name}";
            wantedBy = [ "sys-gui-clients.target" ];
            partOf = [ "sys-gui-clients.target" ];
            script = ''
              sock=/run/nox-relay/${vm.name}-wprs.sock
              # (seldom: one fork per VM that is not up yet)
              until [ -S "$sock" ]; do sleep 10; done
              grants=/run/nox-relay/${vm.name}-grants.sock
              grantArg=()
              [ -S "$grants" ] && grantArg=(--xen-grant-socket="$grants")
              exec ${pkgs.wprs}/bin/wprsc --socket="$sock" \
                --control-socket="$XDG_RUNTIME_DIR/wprsc/${vm.name}/ctrl.sock" \
                --title-prefix="[${vm.name}] " --app-id-prefix="[${vm.name}] " \
                --deny-fullscreen true "''${grantArg[@]}"
            '';
            environment = {
              # %t: the user's runtime dir (sessionStart's link)
              WAYLAND_DISPLAY = "%t/sys-gui-wayland";
              XCURSOR_THEME = theme.cursor.name;
              XCURSOR_SIZE = toString theme.cursor.size;
            };
            serviceConfig = {
              Restart = "always";
              RestartSec = 2;
              # wprsc parses what the VM sends: as in dom0 (tools/vm-gui.nix),
              # the cheap part of the sandbox
              RuntimeDirectory = "wprsc/${vm.name}";
              # ProtectHome hides /run/user: only niri's socket and the own
              # runtime dir come in (the relay sockets live in /run/nox-relay)
              BindReadOnlyPaths = "%t/sys-gui-wayland";
              BindPaths = "%t/wprsc/${vm.name}";
              PrivateUsers = true;
              NoNewPrivileges = true;
              PrivateNetwork = true;
              RestrictAddressFamilies = "AF_UNIX";
              ProtectSystem = "strict";
              ProtectHome = "tmpfs";
              PrivateTmp = true;
              CapabilityBoundingSet = "";
              SystemCallArchitectures = "native";
              LockPersonality = true;
              MemoryDenyWriteExecute = true;
              MemoryMax = "1G";
            };
            unitConfig.StartLimitIntervalSec = 0;
          }
        ) clients
      );
    };

    system.stateVersion = "26.05";
  };
}
