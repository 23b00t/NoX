# dom0 side of sys-usb (v2.6, v2.8.3):
# - `nox usb` / `nox input` (crates/nox-cli usb.rs; data in the registry
#   section `usb`): list the devices in sys-usb, attach/detach them to target
#   VMs over USB/IP (Qubes model), allow an input device for dom0 until it is
#   unplugged; vm-usb-auto (`nox usb auto`) keeps the assignments
#   (defaultOwner, VM restarts, unplugging). State in /run/vm-usb.
# - input proxy: input devices from the registry whitelist (owner `host`) or
#   allowed with `nox usb allow-input` come back from sys-usb over RPC as raw
#   events (cat) into a filtering uinput receiver; others raise a notification
# - USB/IP links: kept connected by modules/xen-links.nix
# - fallback (host profile `usbInputFallback`, for machines whose only
#   keyboard is on USB): if sys-usb is not reachable 120 s after its start,
#   the USB controllers go back to dom0, and with them every USB device.
#   Off by default: a laptop keeps its keyboard (i8042/I2C) anyway, and a
#   broken sys-usb image is undone by booting the previous generation
{
  lib,
  pkgs,
  config,
  vmRegistry,
  ...
}:
let
  cfg = config.services.xen-usb;
  links = import ../vms/usb-links.nix { inherit lib vmRegistry; };
  usbPciPaths = vmRegistry.hardware.pci.devicePaths.usb or [ ];
  inputFallback = vmRegistry.hostProfile.usbInputFallback or false;
  xen = config.virtualisation.xen.package;
  stateDir = "/run/vm-usb";
  noxRpc = "${config.services.nox-rpc.package}/bin/nox-rpc";
  nox = "${config.programs.nox.package}/bin/nox";
  # dom0-only RPC services `usb` (sys-usb, vms/sys-usb) and `usbip` (target
  # VMs, vms/modules/usbip-client.nix): the command on the first line, the
  # answer, then `exit <rc>` as the last line. `rpc_cmd <vm> <service> <cmd…>`
  # prints the answer and returns the rc (1 if the VM does not answer)
  rpcLib = ''
    rpc_cmd() {
      local vm="$1" svc="$2" out rc
      shift 2
      out="$(printf '%s\n' "$*" | ${noxRpc} --dom0 "$svc" "$vm")" || return 1
      rc="''${out##*$'\n'}"
      [[ "$rc" =~ ^exit\ [0-9]+$ ]] || return 1
      [ "$out" = "$rc" ] || printf '%s\n' "''${out%$'\n'*}"
      return "''${rc#exit }"
    }
  '';

  # Target VMs on this host
  targetVms = builtins.filter (
    vm:
    links.isTarget vm
    && config.microvm.vms.${vm}.config.config.microvm.hypervisor == "xen"
    && !links.viaImageDomain config.microvm.vms.${vm}.config.config
  ) (builtins.attrNames config.microvm.vms);

  # Reads raw struct input_event from stdin (sys-usb: cat /dev/input/eventN)
  # and replays it on a uinput device whose capabilities are fixed here, not
  # taken from sys-usb: keyboard keys and mouse buttons/axes only, without
  # power/sleep/wakeup/suspend (logind), radio keys (rfkill) and SysRq (kernel).
  # Everything else (other types, codes, key repeats) is dropped.
  inputRecv = pkgs.writeCBin "xen-input-recv" ''
    #include <fcntl.h>
    #include <linux/uinput.h>
    #include <stdio.h>
    #include <string.h>
    #include <sys/ioctl.h>
    #include <unistd.h>

    static const int rels[] = { REL_X, REL_Y, REL_HWHEEL, REL_WHEEL,
                                REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES };

    static int key_allowed(int code)
    {
      if (code >= BTN_LEFT && code <= BTN_TASK)
        return 1;
      if (code < 1 || code > 255)
        return 0;
      switch (code) {
      case KEY_SYSRQ: case KEY_POWER: case KEY_SLEEP: case KEY_WAKEUP:
      case KEY_SUSPEND: case KEY_RFKILL: case KEY_BLUETOOTH: case KEY_WLAN:
      case KEY_UWB: case KEY_WWAN:
        return 0;
      }
      return 1;
    }

    static int rel_allowed(int code)
    {
      for (size_t i = 0; i < sizeof(rels) / sizeof(rels[0]); i++)
        if (rels[i] == code)
          return 1;
      return 0;
    }

    static int emit(int fd, int type, int code, int value)
    {
      struct input_event ev;
      memset(&ev, 0, sizeof(ev));
      ev.type = type;
      ev.code = code;
      ev.value = value;
      return write(fd, &ev, sizeof(ev)) == sizeof(ev) ? 0 : -1;
    }

    int main(int argc, char **argv)
    {
      struct uinput_setup setup;
      struct input_event ev;
      int fd, pending = 0;

      if (argc != 2) {
        fprintf(stderr, "usage: xen-input-recv <name>\n");
        return 2;
      }
      fd = open("/dev/uinput", O_WRONLY | O_CLOEXEC);
      if (fd < 0) {
        perror("open /dev/uinput");
        return 1;
      }
      ioctl(fd, UI_SET_EVBIT, EV_SYN);
      ioctl(fd, UI_SET_EVBIT, EV_KEY);
      ioctl(fd, UI_SET_EVBIT, EV_REL);
      for (int code = 0; code <= BTN_TASK; code++)
        if (key_allowed(code))
          ioctl(fd, UI_SET_KEYBIT, code);
      for (size_t i = 0; i < sizeof(rels) / sizeof(rels[0]); i++)
        ioctl(fd, UI_SET_RELBIT, rels[i]);

      memset(&setup, 0, sizeof(setup));
      setup.id.bustype = BUS_VIRTUAL;
      snprintf(setup.name, UINPUT_MAX_NAME_SIZE, "xen-input-proxy %s", argv[1]);
      if (ioctl(fd, UI_DEV_SETUP, &setup) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) {
        perror("uinput setup");
        return 1;
      }

      while (fread(&ev, sizeof(ev), 1, stdin) == 1) {
        int ok = 0;
        if (ev.type == EV_KEY)
          ok = key_allowed(ev.code) && (ev.value == 0 || ev.value == 1);
        else if (ev.type == EV_REL)
          ok = rel_allowed(ev.code);
        else if (ev.type == EV_SYN && ev.code == SYN_REPORT && pending) {
          if (emit(fd, EV_SYN, SYN_REPORT, 0) < 0)
            break;
          pending = 0;
        }
        if (ok) {
          if (emit(fd, ev.type, ev.code, ev.value) < 0)
            break;
          pending = 1;
        }
      }

      ioctl(fd, UI_DEV_DESTROY);
      close(fd);
      return 0;
    }
  '';

  inputProxy = pkgs.writeShellScript "xen-input-proxy" ''
    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.libnotify
      ]
    }
    whitelist=" ${lib.concatMapStringsSep " " (d: "${d.vendorId}:${d.productId}") links.inputDevices} "
    ${rpcLib}
    declare -A pids notified
    while true; do
      if inputs="$(rpc_cmd sys-usb usb inputs)"; then
        allowed="$(cat ${stateDir}/input-allowed 2>/dev/null)"
        while read -r ev vp busid; do
          # Fields come from sys-usb: check them strictly
          [[ "$ev" =~ ^event[0-9]+$ && "$vp" =~ ^[0-9a-f]{4}:[0-9a-f]{4}$ \
            && "$busid" =~ ^[0-9]+-[0-9]+(\.[0-9]+)*$ ]] || continue
          if [[ "$whitelist" != *" $vp "* ]] && ! grep -qxF "$busid $vp" <<<"$allowed"; then
            if [ -z "''${notified[$busid/$vp]:-}" ]; then
              echo "input device $vp at $busid is not allowed for dom0"
              DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus" notify-send -u critical \
                "Neues Eingabegerät in sys-usb" \
                "$vp an $busid bleibt in sys-usb. Freigeben bis zum Abziehen: nox usb allow-input $busid" || true
              notified[$busid/$vp]=1
            fi
            continue
          fi
          d="''${vp/:/-}-$ev"
          if [ -z "''${pids[$d]:-}" ] || ! kill -0 "''${pids[$d]}" 2>/dev/null; then
            echo "forwarding $d (busid $busid)"
            printf 'input %s\n' "$ev" | ${noxRpc} --dom0 usb sys-usb \
              | ${inputRecv}/bin/xen-input-recv "$d" &
            pids[$d]=$!
          fi
        done <<<"$inputs"
      fi
      sleep 3
    done
  '';

  # Hand the input devices to a VM and back in one step (e.g. steam): the
  # registry's host-allow devices the VM may own, with --bt also the
  # vm-reserved devices it may take over from sys-usb (Bluetooth adapter)
  usb = vmRegistry.hardware.usb;
  allowedNames = vm: pred: map (d: d.name) (builtins.filter pred (usb.allowedForOwner vm));
  inputVms = builtins.filter (vm: allowedNames vm (d: d.policy == "host-allow") != [ ]) targetVms;
  btNames = map (d: d.name) (
    builtins.filter (
      d: (d.defaultOwner or null) == "sys-usb" && d.allowedOwners or [ ] != [ "sys-usb" ]
    ) usb.vmReserved
  );
  # Data of `nox usb` and `nox input to|back` (registry section `usb`):
  # targets = VMs that take USB devices (admin address, link address);
  # devices = the registry inventory (name with spaces as `_`, allowedOwners
  # `-` = nobody, empty = any); input = per VM the host-allow devices it may
  # own and its Bluetooth adapters (vm-reserved); back = what `nox input
  # back` takes away from VMs
  usbRegistry = {
    targets = map (
      vm:
      let
        r = vmRegistry.byName.${vm};
      in
      {
        name = vm;
        short = r.short or null;
        address = r.ip;
        link = links.addressOf vm;
      }
    ) targetVms;
    devices = map (d: {
      id = "${d.vendorId}:${d.productId}";
      name = lib.replaceStrings [ " " ] [ "_" ] d.name;
      defaultOwner = d.defaultOwner or null;
      allowedOwners = d.allowedOwners or [ "-" ];
    }) usb.devices;
    input = lib.genAttrs inputVms (vm: {
      devices = allowedNames vm (d: d.policy == "host-allow");
      bluetooth = allowedNames vm (d: d.policy == "vm-reserved" && builtins.elem d.name btNames);
    });
    back = lib.unique (map (d: d.name) usb.hostAllow ++ btNames);
  };

  # waybar's Bluetooth icon: the manager where the adapter is. In sys-usb (or
  # nowhere) and in a VM with blueman (usbip-client.nix gives it to every
  # Bluetooth VM by default): blueman there; a VM that turned blueman off
  # (steam pairs only in its own Bluetooth dialog) gets a notification
  noBluemanVms = builtins.filter (
    vm: !(config.microvm.vms.${vm}.config.config.services.blueman.enable or false)
  ) (builtins.attrNames config.microvm.vms);
  btManager = pkgs.writeShellScriptBin "bt-manager" ''
    set -u
    names=" ${lib.concatStringsSep " " btNames} "
    owner=sys-usb
    while read -r _ _ name o _; do
      case "$names" in *" $name "*) owner="$o" ;; esac
    done < <(${nox} usb list | tail -n +2)
    case "$owner" in "" | dom0*) owner=sys-usb ;; esac
    # shellcheck disable=SC2194 # the list is filled in by Nix
    case " ${lib.concatStringsSep " " noBluemanVms} " in
      *" $owner "*)
        exec ${pkgs.libnotify}/bin/notify-send -a bluetooth "Bluetooth" \
          "Bluetooth is currently managed by $owner-vm"
        ;;
    esac
    # The applet is blueman's OBEX agent: without it on the same session bus
    # incoming files (phone → VM) are not accepted. Both end with the window
    # (dbus-run-session ends the bus)
    exec nox run "$owner" dbus-run-session -- sh -c 'blueman-applet & exec blueman-manager'
  '';

  # Give the USB controllers back to dom0
  releaseControllers = ''
    if xl domid ${links.domain} >/dev/null 2>&1; then
      xl destroy ${links.domain} || true
    fi
    ${lib.concatMapStrings (path: ''
      xl pci-assignable-remove -r ${path} || true
    '') usbPciPaths}
  '';
in
{
  options.services.xen-usb = {
    enable = lib.mkEnableOption "dom0 side of sys-usb (nox usb, input proxy, optional fallback)";

    user = lib.mkOption {
      type = lib.types.str;
      default = "user";
      description = "dom0 user that may use the rpc-in relay sockets (nox-rpc --dom0); runs the input proxy and `nox usb`.";
    };

    fallbackTimeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 120;
      description = "Seconds sys-usb gets to become reachable before dom0 takes the USB controllers back (host profile `usbInputFallback`).";
    };
  };

  config = lib.mkIf cfg.enable {
    hardware.uinput.enable = true;

    # The USB devices belong to sys-usb: dom0 binds no audio, camera,
    # Bluetooth, network, modem/serial or storage driver to them in the
    # seconds before the handover. A probe still running when
    # pci-assignable-add pulls the xHCI hung in a 5 s USB timeout and held
    # sys-usb back (xmg 2026-11-25: snd-usb-audio on the webcam mic, 5.3 s);
    # a USB NIC or tethered phone would put dom0 online past sys-net, a
    # stick would be read by dom0. HID stays for the initrd and the
    # fallback. Only when the machine gives sys-usb its controllers
    boot.blacklistedKernelModules = lib.mkIf (usbPciPaths != [ ]) [
      "snd_usb_audio"
      "uvcvideo"
      "btusb"
      "r8152"
      "cdc_ether"
      "cdc_ncm"
      "cdc_mbim"
      "rndis_host"
      "ipheth"
      "ax88179_178a"
      "asix"
      "qmi_wwan"
      "cdc_acm"
      "usb_storage"
      "uas"
    ];

    environment.systemPackages = [ btManager ];

    programs.nox.registry.usb = usbRegistry;

    # `nox usb` state (assignments), runtime only like the assignments themselves
    systemd.tmpfiles.rules = [ "d ${stateDir} 0750 ${cfg.user} users -" ];

    systemd.services = {
      xen-input-proxy = {
        description = "Forward input devices from sys-usb to dom0";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = inputProxy;
          User = cfg.user;
          SupplementaryGroups = [ "uinput" ];
          Restart = "always";
          RestartSec = 5;
          # Sandbox: it turns sys-usb's events into
          # dom0 input. Devices: /dev/uinput only; the rpc socket, the session
          # bus (notify-send) and the allow list are read-only paths
          ProtectSystem = "strict";
          ProtectHome = "read-only";
          PrivateTmp = true;
          DevicePolicy = "closed";
          DeviceAllow = [ "/dev/uinput rw" ];
          PrivateNetwork = true;
          RestrictAddressFamilies = [ "AF_UNIX" ];
          NoNewPrivileges = true;
          CapabilityBoundingSet = "";
          SystemCallFilter = [
            "@system-service"
            "~@privileged @resources"
          ];
          SystemCallArchitectures = "native";
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          ProtectClock = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectControlGroups = true;
          ProtectProc = "invisible";
          MemoryMax = "256M";
          TasksMax = 64;
        };
      };

      vm-usb-auto = {
        description = "Keep USB device assignments (defaultOwner, VM restarts, unplugging)";
        wantedBy = [ "multi-user.target" ];
        # The daemon reads targets and policy from the registry once at start
        restartTriggers = [ config.environment.etc."nox/registry.json".text ];
        # nox-rpc to sys-usb and the VMs, systemctl, timeout (rpc.rs)
        path = [
          config.services.nox-rpc.package
          pkgs.systemd
          pkgs.coreutils
        ];
        serviceConfig = {
          ExecStart = "${nox} usb auto";
          User = cfg.user;
          Restart = "always";
          RestartSec = 5;
        };
      };
    }
    // lib.optionalAttrs inputFallback {
      sys-usb-fallback = {
        description = "Take the USB controllers back if sys-usb does not come up";
        wantedBy = [ "microvm@sys-usb.service" ];
        after = [ "microvm@sys-usb.service" ];
        path = [
          xen
          pkgs.coreutils
          pkgs.bash
          pkgs.systemd
        ];
        serviceConfig = {
          Type = "oneshot";
          TimeoutStartSec = cfg.fallbackTimeout + 60;
        };
        script = ''
          # sys-usb's userland answers dom0's rpc ping (through nox-relay)
          for _ in $(seq ${toString cfg.fallbackTimeout}); do
            if [ "$(timeout 3 ${noxRpc} --dom0 ping sys-usb </dev/null 2>/dev/null)" = ok ]; then
              exit 0
            fi
            sleep 1
          done
          echo "sys-usb not reachable after ${toString cfg.fallbackTimeout} s, giving the USB controllers back to dom0"
          systemctl stop --no-block microvm@sys-usb.service
          sleep 5
          ${releaseControllers}
        '';
      };
    };
  };
}
