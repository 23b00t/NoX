# Rollback (`nox rollback|gc`, crates/nox-cli/src/rollback.rs; xen-migration.md
# "Konzept Rollback"):
# - nox rollback <vm> [--gen n|mark | --mark | --unmark | --reset]: a
#   MicroVM's runner from an older system generation (or its mark) as its
#   `current`, VM restarted. Configuration only, not data (that is `nox backup`)
# - nox gc [--keep n] [-n]: delete old system generations, then GC
#
# State in /var/lib/microvms/<vm> (root's):
# - `rollback`: the runner the VM is rolled back to (indirect GC root),
#   `rollback.info`: line 1 the system it was made under, line 2 the label
#   (generation number or "mark"). Holds over reboots of that system; the
#   activation of any other system (switch, update, rebuild, another boot
#   entry) drops it and sets `current` back to that system's runner
# - `mark`: one known-good runner per VM (indirect GC root): survives `nox gc`
#   (until --unmark)
{
  lib,
  pkgs,
  config,
  ...
}:
let
  microvms = builtins.attrNames (config.microvm.vms or { });

  common = ''
    state=/var/lib/microvms
    # Runner the install unit of a system links as `current`
    runner_of() { # <system> <vm>
      local unit="$1/etc/systemd/system/install-microvm-$2.service" exe
      [ -e "$unit" ] || return 1
      exe="$(sed -n 's/^ExecStart=\([^ ]*\).*/\1/p' "$unit")"
      sed -n 's|^ln -sTf \(/nix/store/[^ ]*\) current$|\1|p' "$exe"
    }
  '';

  # Activation (switch and boot): a rollback made under another system is
  # dropped, `current` goes back to the new system's runner. A VM still
  # running the old runner shows as stale (nox doctor "runners current")
  rollbackSync = pkgs.writeShellScript "vm-rollback-sync" ''
    # The activation's PATH has no sed
    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnused
      ]
    }:$PATH
    ${common}
    sys="$1"
    for info in "$state"/*/rollback.info; do
      [ -e "$info" ] || continue
      dir="''${info%/rollback.info}"
      vm="''${dir##*/}"
      [ "$(head -n1 "$info")" = "$sys" ] && continue
      if r="$(runner_of "$sys" "$vm")" && [ -n "$r" ]; then
        ln -sTf "$r" "$dir/current"
      fi
      rm -f "$dir/rollback" "$info"
      echo "vm-rollback: rollback of $vm dropped (new system)"
    done
  '';

  # Boot: the install units set `current` to the system's runner; a rollback
  # made under this system is put back before the VMs start
  rollbackRestore = pkgs.writeShellScript "vm-rollback-restore" ''
    PATH=${lib.makeBinPath [ pkgs.coreutils ]}:$PATH
    ${common}
    sys="$(readlink -f /run/current-system)"
    for info in "$state"/*/rollback.info; do
      [ -e "$info" ] || continue
      dir="''${info%/rollback.info}"
      [ "$(head -n1 "$info")" = "$sys" ] || continue
      [ -e "$dir/rollback" ] || continue
      ln -sTf "$(readlink "$dir/rollback")" "$dir/current"
      echo "''${dir##*/}: rolled back ($(sed -n 2p "$info"))"
    done
  '';

in
{

  # Runs on every switch and boot
  system.activationScripts.vmRollback = lib.mkIf (microvms != [ ]) ''
    ${rollbackSync} "$systemConfig"
  '';

  systemd.services.vm-rollback-restore = lib.mkIf (microvms != [ ]) {
    description = "Put back the VM rollbacks made under this system";
    after = map (n: "install-microvm-${n}.service") microvms;
    # Everything the install unit is before: set-booted, tap, pci, … read
    # `current` and must see the rollback runner
    before = lib.concatMap (
      n:
      map (u: "${u}@${n}.service") [
        "microvm"
        "microvm-set-booted"
        "microvm-tap-interfaces"
        "microvm-macvtap-interfaces"
        "microvm-pci-devices"
        "microvm-virtiofsd"
      ]
    ) microvms;
    wantedBy = [ "microvms.target" ];
    serviceConfig.Type = "oneshot";
    script = "${rollbackRestore}";
  };
}
