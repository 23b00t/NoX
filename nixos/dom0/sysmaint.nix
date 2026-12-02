# sysmaint: a rescue and maintenance dom0, an extra boot entry next to every
# generation's Xen entry ("… sysmaint" in systemd-boot's menu: hold Space
# after the firmware logo). Boot it when the normal system is broken or when
# something needs more rights than the GUI domain's verbs give (nox.gui.domain
# sys-gui/sys-gui-gpu: the GUI VM only calls dom0's `nox` as its user):
# repairs, nox rebuild, debugging. The same generation, booted with
# - no domain: nox-autostart (the only unit that starts domains at boot) and
#   the audio domain's starter masked, so no infrastructure VM (sys-net,
#   sys-gui, …) and no image domain comes up
# - no graphical session: display manager and cage kiosk masked; getty on
#   the ttys with a normal login
# - devices with dom0's drivers: no xen-pciback.hide (sys-gui-gpu: the
#   iGPU stays with dom0's amdgpu)
#
# Not a NixOS specialisation on purpose: that evaluates the whole dom0 with
# all its embedded VM configs a second time (an hp eval needs ~10 GB as it
# is). Here the generation's own Xen entry (nixpkgs' xen-boot-builder: a Xen
# UKI with a .config section) is copied with a changed kernel line, after
# that builder ran; it deletes every xen-*.conf first, so stale sysmaint
# entries go with it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  masked = [
    "nox-autostart.service"
    "nox-audio-domain.service"
    "display-manager.service"
    "cage-tty1.service"
  ];
  esp = config.boot.loader.efi.efiSysMountPoint;
  install = pkgs.writeShellScript "nox-sysmaint-entries" ''
    set -u
    PATH=${
      lib.makeBinPath [
        pkgs.binutils
        pkgs.coreutils
        pkgs.gawk
        pkgs.gnused
        pkgs.gnugrep
        pkgs.findutils
      ]
    }
    entries="${esp}/loader/entries"
    n=0
    for conf in $(find "$entries" -maxdepth 1 -type f -name 'xen-*.conf' ! -name '*-sysmaint.conf'); do
      name="$(basename "$conf" .conf)"
      efi="${esp}/EFI/nixos/$name.efi"
      [ -f "$efi" ] || continue
      tmp="$(mktemp -d)"
      if objcopy --dump-section .config="$tmp/cfg" "$efi" "$tmp/x.efi" 2>/dev/null &&
        grep -q '^kernel=' "$tmp/cfg"; then
        # The kernel line: without pciback hides, with the masks
        sed -E -e '/^kernel=/{s/ xen[-_]pciback\.hide=[^ ]*//g;s/$/ ${
          lib.concatMapStringsSep " " (u: "systemd.mask=${u}") masked
        }/}' "$tmp/cfg" >"$tmp/cfg.new"
        # Removed and added again at its address (--update-section does not
        # grow a PE section: the longer line came out cut off)
        vma="$(objdump --header --section=.config "$efi" | awk '$2 == ".config" { print "0x" $4 }')"
        if [ -n "$vma" ] && objcopy --remove-section .config --add-section .config="$tmp/cfg.new" \
          --change-section-vma .config="$vma" "$efi" "${esp}/EFI/nixos/$name-sysmaint.efi"; then
          sed -E -e 's/^title (.*)$/title \1 sysmaint/' \
            -e "s|^efi .*$|efi /EFI/nixos/$name-sysmaint.efi|" \
            -e 's/^sort-key (.*)$/sort-key \1-sysmaint/' "$conf" >"$entries/$name-sysmaint.conf"
          n=$((n + 1))
        fi
      fi
      rm -rf "$tmp"
    done
    # Their UKIs for generations that are gone (the conf went with xen-*.conf)
    for efi in "${esp}"/EFI/nixos/xen-*-sysmaint.efi; do
      [ -e "$efi" ] || continue
      [ -e "$entries/$(basename "$efi" .efi).conf" ] || rm -f "$efi"
    done
    echo "sysmaint: $n boot entries"
  '';
in
{
  # After the Xen entries (nixpkgs' xen-dom0.nix sets its builder here)
  boot.loader.systemd-boot.extraInstallCommands = lib.mkAfter "${install}";
}
