# GUI domain, compromise variant (Qubes sys-gui with dom0 keeping the GPU;
# test phase): with `nox.gui.domain = "sys-gui"` the desktop (niri, waybar,
# swaync, rofi, lock screen, login windows) runs in sys-gui (NoX
# vms/sys-gui). Every VM shows its windows there: sys-gui's wprsc reaches
# the VM's wprsd over a vchan straight between the two guests (relay.nix
# `peers`); dom0 keeps no wprs socket or grant broker for them
# (xen-dom0.nix `wprsHere`) and never parses their pixels.
#
# dom0's part:
# - Session: no niri (nox.desktop.enable is off); autologin into cage, which
#   shows sys-gui's desktop full screen over one wprsc (nox-gui-session).
#   If sys-gui does not come, a notice with `nox doctor` instead of a black
#   screen. A dom0 shell: VT2 (Ctrl+Alt+F2), login, then cage with foot.
# - Domain ids: a guest cannot look up another domain's id, so dom0 writes
#   them to keys the guest may only read, and rewrites them when a domain
#   restarts (new id): /local/domain/<vm>/nox-gui/peer (sys-gui's id) and
#   /local/domain/<sys-gui>/nox-gui/<vm> (the VM's id).
# - Status: battery, backlight, temperature, CPU/memory of all domains,
#   volume and microphone as keys sys-gui may read (nox-gui/s-<name>),
#   written when they change; sys-gui's waybar shows them.
# - Fixed verbs sys-gui may call (nox-rpc target `host`, no free
#   arguments): gui-backlight up|down, gui-audio <verb>, gui-mic
#   on|off|status, gui-unlock (password on stdin, checked by dom0's PAM
#   helper).
# - Questions of the nox-rpc policy (`ask`/`warn`) show in sys-gui (its
#   gui-ask); after a VM's (re)start, `nox` asks sys-gui for its tray apps
#   and login windows (gui-autostart).
# - Policy: sys-gui may start programs in every VM (`app`).
{
  config,
  lib,
  pkgs,
  vmRegistry,
  ...
}:
let
  mode = vmRegistry.guiDomain;
  # sys-gui-gpu: sys-gui has the GPU with the panel (and its backlight)
  gpu = mode == "sys-gui-gpu";
  guiDevices = vmRegistry.hardware.pci.devicePaths.gui or [ ];
  clients = map (vm: vm.name) (builtins.filter (vm: (vm.guivm or null) == "sys-gui") vmRegistry.vms);
  xen = config.virtualisation.xen.package;
  inherit (config.nox) user;
  uid = lib.head (lib.splitString ":" config.services.nox-rpc.host.owner);
  desktop = config.nox.desktop;
  # sys-gui-gpu: the VBIOS for the guest. An APU has no ROM BAR; amdgpu reads
  # it from the ACPI table VFCT, whose images name the GPU's PCI address and
  # ids (amdgpu_acpi_vfct_bios). dom0's table, with the image of the panel's
  # GPU moved to the guest address, goes in as xl's acpi_firmware
  # (vms/sys-gui). Layout: ACPI header (36 bytes, checksum at byte 9), UUID
  # (16), u32 VBIOSImageOffset at byte 52; chained images of a 28-byte header
  # { u32 bus, device, function; u16 vendor, device, ssvid, ssid; u32
  # revision, length } and the image.
  # Guest address 00:04.0: libxl puts the first passed-through device after
  # the host bridge, PIIX3, xen-platform and stdvga (guest lspci 2026-12-01)
  vfct = pkgs.writeShellScript "nox-gui-vfct" ''
    set -eu
    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gawk
      ]
    }
    src=''${VFCT_SRC:-/sys/firmware/acpi/tables/VFCT}
    out=''${VFCT_OUT:-/run/nox-gui/vfct.aml}
    host=${lib.escapeShellArg (lib.head guiDevices)}
    hb=$((16#$(echo "$host" | cut -d: -f2))) hd=$((16#$(echo "$host" | cut -d: -f3 | cut -d. -f1))) hf=$(echo "$host" | cut -d. -f2)
    mkdir -p "$(dirname "$out")"
    rm -f "$out"
    [ -r "$src" ] || { echo "dom0 has no VFCT: sys-gui's amdgpu finds no VBIOS"; exit 1; }
    tmp=$out.tmp
    cat "$src" >"$tmp"
    u32() { od -An -tu4 -j "$1" -N4 "$tmp" | tr -d ' '; }
    put() { # put <offset> <byte>…
      o=$1; shift
      for b in "$@"; do
        printf "\\$(printf %03o "$b")" | dd of="$tmp" bs=1 seek="$o" conv=notrunc status=none
        o=$((o + 1))
      done
    }
    len=$(u32 4) off=$(u32 52) found=0
    while [ $((off + 28)) -le "$len" ]; do
      if [ "$(u32 "$off").$(u32 $((off + 4))).$(u32 $((off + 8)))" = "$hb.$hd.$hf" ]; then
        put "$off" 0 0 0 0 4 0 0 0 0 0 0 0
        found=1
      fi
      off=$((off + 28 + $(u32 $((off + 24)))))
    done
    [ "$found" = 1 ] || { echo "VFCT has no image for $host"; exit 1; }
    put 9 0
    sum=$(od -An -tu1 -v "$tmp" | awk '{ for (i = 1; i <= NF; i++) s += $i } END { print s }')
    put 9 $(((256 - sum % 256) % 256))
    mv "$tmp" "$out"
    echo "VFCT for $host as 00:04.0: $out"
  '';
  theme = import ../desktop/theme.nix {
    inherit lib;
    inherit (desktop) theme;
  };
  status = import ../desktop/status.nix { inherit pkgs theme; };

  # sys-gui's niri draws the cursor into its frame (winit backend); cage and
  # dom0's wprsc would draw a second one on top. In dom0 the theme's name
  # resolves to transparent cursors (every name the real theme has), so only
  # niri's is seen, with the VMs' shapes (text, resize)
  blankCursor =
    let
      real = "${theme.cursorPackage pkgs}/share/icons/${theme.cursor.name}";
    in
    pkgs.runCommand "nox-blank-cursor"
      {
        nativeBuildInputs = [
          pkgs.imagemagick
          pkgs.xorg.xcursorgen
        ];
      }
      ''
        dir="$out/share/icons/${theme.cursor.name}"
        mkdir -p "$dir/cursors"
        magick -size 1x1 xc:none PNG32:blank.png
        echo "${toString theme.cursor.size} 0 0 blank.png" > blank.cfg
        xcursorgen blank.cfg "$dir/cursors/blank"
        for f in ${real}/cursors/*; do
          n="$(basename "$f")"
          [ "$n" = blank ] || ln -s blank "$dir/cursors/$n"
        done
        printf '[Icon Theme]\nName=${theme.cursor.name}\nComment=transparent (NoX GUI domain)\n' > "$dir/index.theme"
      '';
  xkb = lib.filterAttrs (_: v: v != "") {
    XKB_DEFAULT_LAYOUT = desktop.keyboard.layout;
    XKB_DEFAULT_VARIANT = desktop.keyboard.variant;
    XKB_DEFAULT_OPTIONS = desktop.keyboard.options;
  };

  # Ids and status, every 2 s; a key is written only when its value changed
  publish = pkgs.writeShellScript "nox-gui-domain" ''
    set -u
    PATH=${
      lib.makeBinPath [
        xen
        pkgs.coreutils
        pkgs.gnused
        pkgs.gawk
        pkgs.inotify-tools
      ]
    }
    declare -A last=() shown=()
    # key <domid> <key> <value>: written by dom0, readable by that domain only
    # (the directory too: a node created below the domain's home would
    # otherwise inherit permissions the guest could use to replace the key)
    # -R: the value as it is (no escapes); sys-gui reads it with -R
    key() {
      xenstore-write -R "/local/domain/$1/$2" "$3" &&
        xenstore-chmod "/local/domain/$1/nox-gui" n0 "r$1" &&
        xenstore-chmod "/local/domain/$1/$2" n0 "r$1"
    }
    # status <name> <value>: sys-gui's waybar module (desktop/waybar.nix
    # hostStatus)
    status() {
      [ -n "$gui" ] || return 0
      [ "''${shown[$1]:-}" = "$gui:$2" ] && return 0
      key "$gui" "nox-gui/s-$1" "$2" && shown[$1]="$gui:$2"
    }
    user=/run/user/${uid}/nox-gui
    # slurp <var> <file>: the file without its last newline, no fork
    slurp() {
      local -n out=$1
      out=""
      [ -r "$2" ] || return 1
      IFS= read -r -d "" out <"$2" || true
      out="''${out%$'\n'}"
    }
    slow=-10 gui=""
    while true; do
      # A new volume or microphone first (the wake-up below is for them),
      # with the last round's id of sys-gui; then the ids
      slurp v "$user/volume" && status volume "$v"
      slurp v "$user/mic" && status mic "$v"
      # One `xl list` per round (not one `xl domid` per VM): name -> id
      declare -A id=()
      while read -r name domid _; do
        [[ "$domid" =~ ^[0-9]+$ ]] && id[$name]="$domid"
      done < <(xl list 2>/dev/null)
      gui="''${id[sys-gui-vm]:-}"
      for vm in ${lib.escapeShellArgs clients}; do
        dom="''${id[$vm-vm]:-}"
        state="$gui:$dom"
        [ "''${last[$vm]:-}" = "$state" ] && continue
        # Not both running: nothing to connect (a new id comes with the start)
        if [ -z "$gui" ] || [ -z "$dom" ]; then
          last[$vm]="$state"
          continue
        fi
        # A failed write (domain just going away) is tried again next round
        if key "$dom" nox-gui/peer "$gui" && key "$gui" "nox-gui/$vm" "$dom"; then
          echo "$vm ($dom) <-> sys-gui ($gui)"
          last[$vm]="$state"
        fi
      done
      # Few forks per round (each costs page-table hypercalls in a PV dom0):
      # files read by bash itself, temperature and battery every 10 s.
      # Volume and microphone come from dom0's user (nox-gui-status-user)
      slurp v /run/xen-stats/cpu && status cpu "$v"
      slurp v /run/xen-stats/mem && status mem "$v"
      slurp v "$user/volume" && status volume "$v"
      slurp v "$user/mic" && status mic "$v"
      ${lib.optionalString (!gpu) ''status backlight "$(${status.backlight})"''}
      if [ $((SECONDS - slow)) -ge 10 ]; then
        status temp "$(${pkgs.bash}/bin/bash ${pkgs.writeText "cputemp.sh" status.cputemp})"
        status battery "$(${status.battery})"
        slow=$SECONDS
      fi
      # The next round after 2 s, or at once when dom0's user wrote a new
      # volume or microphone (a key press in sys-gui: shown within ms)
      # (exit 1 = no watch: the plain pause)
      rc=1
      [ -d "$user" ] && { inotifywait -qq -t 2 -e moved_to "$user" >/dev/null 2>&1; rc=$?; }
      [ "$rc" != 1 ] || sleep 2
    done
  '';

  # dom0's user: volume and microphone (its PipeWire, nox mic)
  # status.volume and status.vmMic call wpctl and systemctl from PATH
  statusPath = lib.makeBinPath [
    (if vmRegistry.audioDomain == "sys-audio-pci" then "/run/current-system/sw" else pkgs.wireplumber)
    pkgs.gawk
    pkgs.coreutils
    config.systemd.package
  ];
  publishUser = pkgs.writeShellScript "nox-gui-status-user" ''
    set -u
    PATH=${statusPath}
    dir="$XDG_RUNTIME_DIR/nox-gui"
    mkdir -p "$dir"
    declare -A cur=()
    # Only a changed value is written (its rename wakes nox-gui-domain)
    write() {
      [ "''${cur[$1]:-}" = "$2" ] && return 0
      printf '%s\n' "$2" >"$dir/$1.tmp" && mv "$dir/$1.tmp" "$dir/$1" && cur[$1]="$2"
    }
    update() {
      write volume "$(${status.volume})"
      write mic "$(${status.vmMic})"
    }
    ${
      if vmRegistry.audioDomain == "sys-audio-pci" then
        ''
          # The card is sys-audio's: asked every 2 s
          while true; do
            update
            sleep 2
          done
        ''
      else
        ''
          # On PipeWire's events: a node (volume, mute, a new sink) or the
          # metadata (default device) changed; a burst of them is one update.
          # Every 5 s anyway (nox mic on|off has no PipeWire event)
          while true; do
            update
            while true; do
              if IFS= read -r -t 5 line; then
                [[ "$line" =~ type:\ PipeWire:Interface:(Node|Metadata) ]] || continue
                for ((n = 0; n < 1000; n++)); do IFS= read -r -t 0.05 _ || break; done
              elif [ $? -le 128 ]; then
                break
              fi
              update
            done < <(exec ${config.services.pipewire.package}/bin/pw-mon -N -o -a 2>/dev/null)
            sleep 2
          done
        ''
    }
  '';

  # The verbs (services.nox-rpc.host.handlers): only sys-gui, fixed words
  onlyGuiHead = ''
    if [ "$source" != sys-gui ]; then
      echo "error: only sys-gui"
      exit 1
    fi
  '';
  onlyGui = onlyGuiHead + ''
    IFS= read -r verb || verb=""
  '';
  # The card: dom0's PipeWire, or sys-audio's (audio-domain.nix: its wpctl)
  wpctl =
    if vmRegistry.audioDomain == "sys-audio-pci" then
      "/run/current-system/sw/bin/wpctl"
    else
      "${pkgs.wireplumber}/bin/wpctl";
  handlers = {
    gui-backlight = onlyGui + ''
      case "$verb" in
        up) step=5%+ ;;
        down) step=5%- ;;
        *) echo "error: unknown verb"; exit 1 ;;
      esac
      # Without a logind session: sysfs, writable for the group video (udev
      # rule below)
      if ${pkgs.brightnessctl}/bin/brightnessctl -q -e4 -n2 set "$step"; then
        echo ok
      else
        echo "error: brightnessctl failed"
        exit 1
      fi
    '';
    gui-audio = onlyGui + ''
      case "$verb" in
        volume-up) ${wpctl} set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+ ;;
        volume-down) ${wpctl} set-volume @DEFAULT_AUDIO_SINK@ 5%- ;;
        mute) ${wpctl} set-mute @DEFAULT_AUDIO_SINK@ toggle ;;
        mic-mute) ${wpctl} set-mute @DEFAULT_AUDIO_SOURCE@ toggle ;;
        mic-up) ${wpctl} set-volume -l 1 @DEFAULT_AUDIO_SOURCE@ 5%+ ;;
        mic-down) ${wpctl} set-volume @DEFAULT_AUDIO_SOURCE@ 5%- ;;
        *) echo "error: unknown verb"; exit 1 ;;
      esac
      # The new volume at once, not with nox-gui-status-user's next round
      d="$XDG_RUNTIME_DIR/nox-gui"
      # (a handler's PATH has no wpctl: an empty value hid waybar's icon)
      PATH=${statusPath}:$PATH
      if [ -d "$d" ]; then
        case "$verb" in
          mic-*) printf '%s\n' "$(${status.vmMic})" >"$d/mic.tmp" && mv "$d/mic.tmp" "$d/mic" ;;
          *) printf '%s\n' "$(${status.volume})" >"$d/volume.tmp" && mv "$d/volume.tmp" "$d/volume" ;;
        esac
      fi
      echo ok
    '';
    # A VM that is not running yet (nox run from sys-gui): only `start`, only
    # the VMs sys-gui shows (polkit rule below)
    gui-start = onlyGui + ''
      case " ${lib.concatStringsSep " " clients} " in
        *" $verb "*) ;;
        *) echo "error: unknown vm"; exit 1 ;;
      esac
      unit="microvm@$verb.service"
      if ${config.systemd.package}/bin/systemctl is-active --quiet "$unit"; then
        echo running
      elif ${config.systemd.package}/bin/systemctl start --no-block "$unit"; then
        echo started
      else
        echo "error: start failed"
      fi
    '';
    # As `nox mic` (crates/nox-cli): the VMs' recording server
    gui-mic = onlyGui + ''
      sc() { ${config.systemd.package}/bin/systemctl --user "$@" nox-pulse-mic.service; }
      case "$verb" in
        on) sc start && echo on ;;
        off) sc stop && echo off ;;
        status) if sc is-active --quiet; then echo on; else echo off; fi ;;
        *) echo "error: unknown verb"; exit 1 ;;
      esac
    '';
    # `nox <args>` typed in sys-gui (its nox shim): run here as dom0's user,
    # the output back, the exit code as the last line. stdin: the arguments,
    # NUL-separated (no shell in between); no tty, so nox's questions get EOF.
    # What needs root: the polkit rule below (VM units) or sysmaint
    gui-nox = ''
      if [ "$source" != sys-gui ]; then
        echo "error: only sys-gui"
        exit 1
      fi
      args=()
      while IFS= read -r -d "" a; do
        if [ "''${#args[@]}" -ge 64 ] || [ "''${#a}" -gt 4096 ]; then
          echo "error: too many or too long arguments"
          exit 1
        fi
        args+=("$a")
      done
      export PATH=/run/wrappers/bin:/run/current-system/sw/bin:$PATH
      rc=0
      nox "''${args[@]}" </dev/null 2>&1 || rc=$?
      printf '\036nox-exit %s\n' "$rc"
    '';
    # `nox <args>` in a terminal of sys-gui (its nox shim, stdin a tty): run
    # here as dom0's user in a pty, the call's stream is the terminal (the
    # shim puts its tty in raw mode, the pty here echoes and turns Ctrl+C
    # into SIGINT), so sudo asks for the user's password, nox's questions and
    # `nox ssh|xen|root` sessions work. Header line: id (16 hex, names the
    # session for gui-tty-ctl), rows, cols, TERM, the number of arguments;
    # then the arguments NUL-terminated, then the terminal's bytes. The exit
    # code goes to a file gui-tty-ctl hands back
    gui-tty = onlyGuiHead + ''
      IFS=' ' read -r id rows cols term argc || exit 1
      if ! [[ "$id" =~ ^[0-9a-f]{16}$ && "$rows" =~ ^[0-9]{1,4}$ && "$cols" =~ ^[0-9]{1,4}$ &&
        "$term" =~ ^[A-Za-z0-9.+_-]{1,64}$ && "$argc" =~ ^(0|[1-9][0-9]?)$ ]] || [ "$argc" -gt 64 ]; then
        echo "error: bad header"
        exit 1
      fi
      args=()
      for ((i = 0; i < argc; i++)); do
        IFS= read -r -d "" a || exit 1
        if [ "''${#a}" -gt 4096 ]; then
          echo "error: argument too long"
          exit 1
        fi
        args+=("$a")
      done
      state="$XDG_RUNTIME_DIR/nox-gui-tty"
      mkdir -p -m 0700 "$state"
      rm -f "$state/$id".*
      export PATH=/run/wrappers/bin:/run/current-system/sw/bin:$PATH TERM="$term"
      # script runs $SHELL -c (the user's login shell may be zsh): bash for
      # the quoting below
      export SHELL=${pkgs.bash}/bin/bash
      cmd="stty rows $rows cols $cols; tty >$state/$id.tty; exec nox"
      [ "''${#args[@]}" -eq 0 ] || cmd="$cmd $(printf '%q ' "''${args[@]}")"
      rc=0
      ${pkgs.util-linux}/bin/script -q -f -e -E always -c "$cmd" /dev/null || rc=$?
      printf '%s\n' "$rc" >"$state/$id.rc"
      rm -f "$state/$id.tty"
    '';
    # gui-tty's session: `rc <id>` its exit code (once, then gone),
    # `size <id> <rows> <cols>` the terminal's new size (SIGWINCH in the pty)
    gui-tty-ctl = onlyGuiHead + ''
      IFS=' ' read -r what id rows cols || exit 1
      [[ "$id" =~ ^[0-9a-f]{16}$ ]] || { echo "error: bad id"; exit 1; }
      state="$XDG_RUNTIME_DIR/nox-gui-tty"
      case "$what" in
        rc)
          # The session's end may still be on its way: up to 2 s
          for _ in $(seq 20); do [ -e "$state/$id.rc" ] && break; sleep 0.1; done
          cat "$state/$id.rc" 2>/dev/null || echo 255
          rm -f "$state/$id.rc"
          ;;
        size)
          [[ "$rows" =~ ^[0-9]{1,4}$ && "$cols" =~ ^[0-9]{1,4}$ ]] || { echo "error: bad size"; exit 1; }
          t="$(cat "$state/$id.tty" 2>/dev/null)"
          [[ "$t" =~ ^/dev/pts/[0-9]+$ ]] && stty -F "$t" rows "$rows" cols "$cols" && echo ok
          ;;
        *) echo "error: unknown verb"; exit 1 ;;
      esac
    '';
    # sys-gui's power menu (vms/sys-gui): dom0 (the whole machine) off or
    # restarted the normal way (the VMs shut down cleanly), polkit rule
    # below. test-*: only what would be done, and whether polkit allows it
    gui-power = onlyGui + ''
      case "$verb" in
        poweroff | reboot)
          if ${config.systemd.package}/bin/systemctl "$verb"; then echo ok; else echo "error: systemctl $verb failed"; fi
          ;;
        test-poweroff | test-reboot)
          v="''${verb#test-}"
          a=power-off
          [ "$v" = reboot ] && a=reboot
          ${lib.getBin config.security.polkit.package}/bin/pkcheck --action-id "org.freedesktop.login1.$a" --process $$ &&
            ${config.systemd.package}/bin/systemctl --dry-run "$v" 2>&1 && echo "ok (test: nothing done)"
          ;;
        *) echo "error: unknown verb"; exit 1 ;;
      esac
    '';
    # sys-gui's lock screen (pam_exec): the password on stdin, checked
    # against dom0's user by PAM's helper (same uid); one check at a time,
    # 2 s after a wrong one
    gui-unlock = ''
      if [ "$source" != sys-gui ]; then
        echo "error: only sys-gui"
        exit 1
      fi
      exec 9>"$XDG_RUNTIME_DIR/nox-gui-unlock.lock"
      ${pkgs.util-linux}/bin/flock 9
      # pam_exec sends the password without its NUL; unix_chkpwd needs it
      # ("no password supplied" otherwise)
      if { ${pkgs.coreutils}/bin/head -c 511 | ${pkgs.coreutils}/bin/tr -d '\0'; printf '\0'; } |
        /run/wrappers/bin/unix_chkpwd ${lib.escapeShellArg user} nonull; then
        echo ok
      else
        sleep 2
        echo denied
      fi
    '';
  };

  # sys-gui-gpu drives the backlight itself
  activeHandlers = if gpu then removeAttrs handlers [ "gui-backlight" ] else handlers;

  # nox-rpcd's questions: shown in sys-gui (its gui-ask runs the same rofi
  # dialog, dom0/ask.nix); no answer = deny
  askInGui = pkgs.writeShellScript "nox-ask-gui" ''
    answer="$(printf '%s\0' "$@" | timeout 45 ${config.services.nox-rpc.package}/bin/nox-rpc --dom0 gui-ask sys-gui 2>/dev/null)"
    [ "$answer" = allow ]
  '';

  # nox start|restart <vm> (crates/nox-cli manage.rs): the VM's tray apps
  # and login windows come from sys-gui's session
  autostartShim =
    tool:
    pkgs.writeShellScriptBin tool ''
      for vm in "$@"; do
        printf '%s %s\n' ${tool} "$vm" | timeout 30 ${config.services.nox-rpc.package}/bin/nox-rpc --dom0 gui-autostart sys-gui >/dev/null 2>&1 || true
      done
    '';

  # In cage on tty1: sys-gui's desktop full screen; starts it again when it
  # ends. The fixed token: sys-gui runs niri once (a second start answers
  # "already started")
  session = pkgs.writeShellScript "nox-gui-session" ''
    set -u
    # cage-tty1 is a system unit: its PATH lacks the profile
    export PATH=/run/wrappers/bin:/run/current-system/sw/bin:$PATH
    token=9c1d5e7a0b3f4c21
    notice=""
    fallback() {
      [ -n "$notice" ] && kill -0 "$notice" 2>/dev/null && return
      ${pkgs.foot}/bin/foot --app-id=nox-gui-notice sh -c '
        echo "sys-gui is not there (yet). Ctrl+Alt+F2: dom0 shell (login)."
        echo "This notice closes once sys-gui shows up."
        echo
        nox doctor 2>&1 | tail -n 30
        sleep infinity' &
      notice=$!
    }
    while true; do
      up=""
      for _ in $(seq 60); do
        if [ -e /run/nox-relay/sys-gui.ready ] && [ -S /run/nox-relay/sys-gui-wprs.sock ]; then
          up=1
          break
        fi
        sleep 1
      done
      if [ -z "$up" ]; then
        fallback
        continue
      fi
      NOX_APP_TOKEN=$token vm-gui sys-gui sys-gui-desktop >/dev/null 2>&1 || {
        sleep 3
        continue
      }
      [ -z "$notice" ] || kill "$notice" 2>/dev/null
      notice=""
      # wprsc@sys-gui ends with sys-gui (or niri's last window); every 10 s
      # the desktop is started again if niri ended (same token: no-op)
      n=0
      while systemctl --user is-active --quiet wprsc@sys-gui; do
        sleep 2
        n=$((n + 1))
        if [ $((n % 5)) -eq 0 ]; then
          NOX_APP_TOKEN=$token vm-gui sys-gui sys-gui-desktop >/dev/null 2>&1 || true
        fi
      done
      sleep 1
    done
  '';
in
{
  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !gpu || guiDevices != [ ];
          message = "NoX: nox.gui.domain = \"sys-gui-gpu\" needs the GPU that drives the panel in the machine's pciDevicePaths.gui.";
        }
        {
          assertion = mode == "dom0" || vmRegistry.byName ? sys-gui;
          message = "NoX: nox.gui.domain = \"${mode}\" needs the VM sys-gui (nox.infra.sys-gui, enabled by it; vms.sys-gui.enable must not be false on this machine).";
        }
      ];
    }

    (lib.mkIf (mode != "dom0" && clients != [ ]) {
      systemd.services.nox-gui-domain = {
        description = "Domain ids and status for the GUI domain (sys-gui)";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = publish;
          Restart = "always";
          RestartSec = 2;
        };
      };

      services.nox-rpc.host.policy = lib.mkBefore (
        map (vm: {
          service = "app";
          source = "sys-gui";
          target = vm;
          action = "allow";
        }) clients
        # vm-clip in sys-gui (the store and the rules live there)
        ++ map (vm: {
          service = "clip";
          source = "sys-gui";
          target = vm;
          action = "allow";
        }) clients
        ++ map (service: {
          inherit service;
          source = "sys-gui";
          target = "host";
          action = "allow";
        }) (builtins.attrNames activeHandlers)
      );
    })

    # Both GUI domain modes: verbs, rights, status, the desktop settings
    (lib.mkIf (mode != "dom0") {
      # gui-start: dom0's user may start (only start) the VMs sys-gui shows,
      # without a password (Qubes: the GUI domain starts qubes through the
      # admin API under policy)
      security.polkit.extraConfig = ''
        polkit.addRule(function (action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              subject.user == "${user}" && action.lookup("verb") == "start" &&
              /^microvm@(${lib.concatStringsSep "|" clients})\.service$/.test(action.lookup("unit"))) {
            return polkit.Result.YES;
          }
        });
        // gui-power: dom0's user (no logind session here) may power off and
        // restart the machine, as from a local session
        polkit.addRule(function (action, subject) {
          if (subject.user == "${user}" &&
              /^org\.freedesktop\.login1\.(power-off|reboot)(-multiple-sessions)?$/.test(action.id)) {
            return polkit.Result.YES;
          }
        });
      '';

      # gui-nox: `nox start|stop|restart` (crates/nox-cli manage.rs) call
      # `sudo systemctl <verb> <unit>`; the handler has no tty to ask for a
      # password. Only these unit verbs; whatever else needs root (update,
      # rebuild, gc, rollback, backup restore) stays with a password: the
      # dom0 shell or the sysmaint boot entry (dom0/sysmaint.nix)
      # (a regex, not `microvm@*`: a glob would also match further units)
      security.sudo.extraRules = [
        {
          users = [ user ];
          commands = [
            {
              command = "/run/current-system/sw/bin/systemctl ^(start|stop|restart) (microvm|xen-image)@[a-z0-9-]+([.]service)?$";
              options = [ "NOPASSWD" ];
            }
          ];
        }
      ];

      services.nox-rpc.host = {
        handlers = activeHandlers;
        askCommand = lib.mkForce askInGui;
      };

      systemd.user.services.nox-gui-status-user = {
        description = "Volume and microphone for the GUI domain's waybar";
        wantedBy = [ "default.target" ];
        serviceConfig = {
          ExecStart = publishUser;
          Restart = "always";
          RestartSec = 2;
        };
      };

      environment.systemPackages = [
        (autostartShim "vm-tray")
        (autostartShim "vm-autostart")
      ];

      # The desktop settings of this machine (machines' nox.desktop: binds,
      # login windows, keyboard, wallpapers) and its launcher entries go to
      # sys-gui, where NoX's desktop modules run; in dom0 they only hold the
      # user's definitions (the modules are off)
      microvm.vms.sys-gui.config = {
        nox.desktop = {
          inherit (desktop) compositor keyboard;
          # dom0's terminal tab: dom0's shell is on VT2 (sys-gui-gpu: the
          # sysmaint boot entry), not a window here
          login = desktop.login // {
            terminalTabs = builtins.filter (t: t != "dom0") desktop.login.terminalTabs;
          };
          niri.settings = desktop.niri.settings;
          wpaperd.settings = desktop.wpaperd.settings;
          swaync = { inherit (desktop.swaync) settings style; };
          swaylock = { inherit (desktop.swaylock) image settings; };
        };
        # Image domains are not shown in sys-gui
        nox.desktopEntries = lib.filterAttrs (
          _: e: !builtins.any (d: lib.hasPrefix "nox run ${d.name} " e.exec) vmRegistry.imageDomains
        ) config.nox.desktopEntries;
      };
    })

    # sys-gui: dom0 keeps the GPU and shows sys-gui in cage
    (lib.mkIf (mode == "sys-gui") {
      # gui-backlight runs as the user without a logind session: the backlight
      # writable for the group video (brightnessctl's udev rule)
      services.udev.packages = [ pkgs.brightnessctl ];
      users.users.${user}.extraGroups = [ "video" ];

      # tty1: cage with sys-gui (no display manager, no niri in dom0)
      services.cage = {
        enable = true;
        inherit user;
        program = session;
        # -s: Ctrl+Alt+F<n> switches VTs (VT2: dom0 shell). -d: cage answers
        # xdg-decoration with server side (without it: client side, and
        # sys-gui's niri, a winit window over wprs, drew its fallback frame
        # and lost 8 px right, 32 px at the bottom; 2026-11-30)
        extraArguments = [
          "-s"
          "-d"
        ];
        environment = xkb // {
          XCURSOR_THEME = theme.cursor.name;
          XCURSOR_SIZE = toString theme.cursor.size;
          # blankCursor (a system unit has no profile in XDG_DATA_DIRS)
          XCURSOR_PATH = "/run/current-system/sw/share/icons";
        };
      };
      # cage-tty1 starts with the boot, sys-gui (autostart) next to it
      systemd.services.cage-tty1 = lib.mkIf config.services.cage.enable {
        wants = [ "microvm@sys-gui.service" ];
      };

      # VT2: getty login, then foot in cage; when it ends, the text shell
      # stays (a cage that fails never locks the user out)
      environment.loginShellInit = ''
        if [ "$(tty)" = /dev/tty2 ] && [ -z "''${WAYLAND_DISPLAY:-}" ]; then
          ${
            lib.concatStrings (lib.mapAttrsToList (n: v: "${n}=${lib.escapeShellArg v} ") xkb)
          }${pkgs.cage}/bin/cage -s -d -- ${pkgs.foot}/bin/foot
        fi
      '';

      environment.systemPackages = [
        blankCursor
        pkgs.cage
      ];
    })

    # sys-gui-gpu: the GPU with the panel belongs to sys-gui (an HVM,
    # vms/sys-gui). dom0 never binds it: hidden at boot (pciback before
    # amdgpu/i915), so dom0 has no display; its keyboard and touchpad go to
    # sys-gui (gui-input.nix). Rescue: the sysmaint boot entry (no hide
    # there, dom0 keeps the GPU)
    (lib.mkIf gpu {
      boot.initrd.kernelModules = [ "xen_pciback" ];
      boot.kernelParams = [
        "xen-pciback.hide=${lib.concatMapStrings (p: "(${p})") guiDevices}"
      ];
      systemd.services."microvm@sys-gui" = {
        # At boot: no cage here wants it (the kiosk mode's cage-tty1 does);
        # the machines' microvm.autostart lists leave sys-gui out
        wantedBy = [ "multi-user.target" ];
        # "+": as root (VFCT is root's)
        serviceConfig.ExecStartPre = [ "+${vfct}" ];
      };
      # No session of dom0's user here (no cage, no login on a seat): its
      # manager comes with the boot (PipeWire, the VMs' pulse servers, the
      # status for waybar), and while dom0 keeps the sound card, the group
      # audio opens it (logind hands the device ACLs only to a seat's
      # session). Without both, sound came only after an SSH login and
      # WirePlumber saw no card (mute and volume hit the VMs' loopback sink;
      # 2026-12-01)
      users.users.${user} = {
        linger = true;
        extraGroups = lib.optional (vmRegistry.audioDomain != "sys-audio-pci") "audio";
      };
      # The manager is part of the system here: an activation starts it again
      # when it ended (logind does not while a session of the user remains;
      # the VMs' sound and waybar's volume stayed away, 2026-12-01)
      systemd.services."user@${uid}" = {
        overrideStrategy = "asDropin";
        wantedBy = [ "multi-user.target" ];
      };
    })
  ];
}
