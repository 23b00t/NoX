# Password model of dom0's nox, three levels:
# 1. no password: start, stop and restart of the registry's domains (polkit,
#    exactly these units and verbs: nox start/stop/restart/disp/run/exec,
#    printers), the read-only xl calls of nox doctor, disp, fetch and lab, and
#    nox lab attach/detach (sudo, exact command lines from the registry).
#    nox exec/run/list/copy/pull/usb/input back need no root at all
# 2. a confirmation, no password: nox gc, nox rollback (the root helper
#    nox-priv, sudo without a password; it takes VM names and generation
#    numbers only, never paths), nox input to and USB input devices to a VM
#    (nox asks itself, rofi without a terminal; -y skips it)
# 3. the password: everything that changes dom0 (nox rebuild/update
#    --switch, dom0 rollback, restore into dom0, xl destroy, any other sudo)
{
  lib,
  pkgs,
  config,
  vmRegistry,
  ...
}:
let
  inherit (config.nox) user;
  domains = config.programs.nox.registry.domains;
  lab = config.programs.nox.registry.lab or [ ];
  microvms = builtins.attrNames (config.microvm.vms or { });
  hasSysUsb = (config.services.xen-usb.enable or false) && config.microvm.vms ? sys-usb;
  usbDomain = (import ../../vms/usb-links.nix { inherit lib vmRegistry; }).domain;

  xl = "/run/current-system/sw/bin/xl";
  # sudoers needs `:`, `=`, `,` and `\` in a command's arguments escaped
  # (the lab rules carry a MAC and key=value arguments)
  nopasswd = command: {
    command = lib.replaceStrings [ "\\" ":" "=" "," ] [ "\\\\" "\\:" "\\=" "\\," ] command;
    options = [ "NOPASSWD" ];
  };

  # Level 2: `nox rollback` and `nox gc` (crates/nox-cli/src/rollback.rs,
  # state: vm-rollback.nix). Root works out every path itself from the VM
  # name and the generation number: a runner chosen by the user would be
  # code that microvm@<vm> starts as root
  noxPriv = pkgs.writeShellScriptBin "nox-priv" ''
    set -euo pipefail
    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnused
        config.nix.package
      ]
    }
    state=/var/lib/microvms
    profiles=/nix/var/nix/profiles
    die() { echo "nox-priv: $*" >&2; exit 2; }
    microvm() {
      case "$1" in
        ${lib.concatStringsSep "|" (if microvms == [ ] then [ "''" ] else microvms)}) ;;
        *) die "not a MicroVM: $1" ;;
      esac
    }
    # Runner the install unit of a system links as `current` (vm-rollback.nix)
    runner_of() { # <system> <vm>
      local unit="$1/etc/systemd/system/install-microvm-$2.service" exe
      [ -e "$unit" ] || return 1
      exe="$(sed -n 's/^ExecStart=\([^ ]*\).*/\1/p' "$unit")"
      sed -n 's|^ln -sTf \(/nix/store/[^ ]*\) current$|\1|p' "$exe"
    }
    verb="''${1:-}"
    shift || true
    case "$verb" in
      rollback-gen) # <vm> <n|mark>
        [ $# -eq 2 ] || die "usage: rollback-gen <vm> <n|mark>"
        microvm "$1"
        dir="$state/$1"
        if [ "$2" = mark ]; then
          r="$(readlink "$dir/mark")" || die "$1 has no mark"
        else
          [[ "$2" =~ ^[0-9]{1,6}$ ]] || die "not a generation: $2"
          link="$profiles/system-$2-link"
          [ -e "$link" ] || die "no generation $2"
          r="$(runner_of "$link" "$1")" || true
          [ -n "$r" ] || die "generation $2 has no $1"
        fi
        nix-store --realise "$r" --add-root "$dir/rollback" >/dev/null
        printf '%s\n%s\n' "$(readlink -f /run/current-system)" "$2" >"$dir/rollback.info"
        ln -sTf "$r" "$dir/current"
        ;;
      rollback-mark) # <vm>: what it starts from now
        [ $# -eq 1 ] || die "usage: rollback-mark <vm>"
        microvm "$1"
        r="$(readlink "$state/$1/current")" || die "$state/$1/current: not a link"
        nix-store --realise "$r" --add-root "$state/$1/mark" >/dev/null
        ;;
      rollback-unmark) # <vm>
        [ $# -eq 1 ] || die "usage: rollback-unmark <vm>"
        microvm "$1"
        rm -f "$state/$1/mark"
        ;;
      rollback-reset) # <vm>: back to the running system's runner
        [ $# -eq 1 ] || die "usage: rollback-reset <vm>"
        microvm "$1"
        r="$(runner_of /run/current-system "$1")" || true
        [ -n "$r" ] || die "the running system has no runner for $1"
        ln -sTf "$r" "$state/$1/current"
        rm -f "$state/$1/rollback" "$state/$1/rollback.info"
        ;;
      gc) # [<n>...]: drop these system generations, then collect garbage
        for n in "$@"; do
          [[ "$n" =~ ^[0-9]{1,6}$ ]] || die "not a generation: $n"
        done
        if [ $# -gt 0 ]; then
          nix-env -p "$profiles/system" --delete-generations "$@"
          # The boot menu without the dropped entries
          "$profiles/system/bin/switch-to-configuration" boot
        fi
        nix-store --gc
        if [ -x /run/current-system/sw/bin/nox-image ]; then
          /run/current-system/sw/bin/nox-image gc
        fi
        ;;
      *) die "usage: nox-priv rollback-gen|rollback-mark|rollback-unmark|rollback-reset|gc ..." ;;
    esac
  '';

  # Level 1 for the registry's domains, nothing else (polkit sees the unit
  # as systemd resolved it, one check per unit)
  units = map (d: "${d.unit}.service") domains;
  polkitRule = ''
    // NoX: ${user} starts, stops and restarts the registry's domains
    polkit.addRule(function (action, subject) {
      if (action.id != "org.freedesktop.systemd1.manage-units" || subject.user != "${user}")
        return polkit.Result.NOT_HANDLED;
      var units = ${builtins.toJSON units};
      var verbs = ["start", "stop", "restart"];
      if (units.indexOf(action.lookup("unit")) >= 0 && verbs.indexOf(action.lookup("verb")) >= 0)
        return polkit.Result.YES;
      return polkit.Result.NOT_HANDLED;
    });
  '';
in
{
  environment.systemPackages = [ noxPriv ];

  security.polkit.extraConfig = lib.mkIf (domains != [ ]) polkitRule;

  security.sudo.extraRules = [
    {
      users = [ user ];
      commands = map nopasswd (
        [
          # Level 2: nox gc, nox rollback (the confirmation is nox's)
          "/run/current-system/sw/bin/nox-priv *"
          # nox doctor (Xen's log, `memory <vm>`: the short list only, the
          # long form hangs on oxenstored), nox disp (free memory before a
          # start), nox fetch (memory, threads, Xen version)
          "${xl} dmesg"
          "${xl} list"
          "${xl} info free_memory"
          "${xl} info"
        ]
        # nox doctor and nox lab: does the domain run
        ++ map (d: "${xl} domid ${d}") (
          lib.unique (
            builtins.filter (d: d != "") (map (d: d.domain) config.programs.nox.registry.doctor.domains)
            ++ lib.optionals (lab != [ ]) ([ "sys-firewall-vm" ] ++ map (t: "${t.name}-vm") lab)
          )
        )
        # nox doctor `usb controllers`
        ++ lib.optional hasSysUsb "${xl} pci-list ${usbDomain}"
        # nox lab attach/detach: exactly the registry's vif on vm-lab
        ++ lib.concatMap (t: [
          "${xl} network-list ${t.name}-vm"
          "${xl} network-attach ${t.name}-vm mac=${t.mac} bridge=vm-lab backend=sys-firewall-vm"
          "${xl} network-detach ${t.name}-vm ${t.mac}"
        ]) lab
      );
    }
  ];
}
