# Thunar as a GUI file manager, opt-in per VM with `apps.thunar = { };`
# (catalog entry in registry/apps.nix; yazi stays installed) or with
# `explorer = "thunar";` (what dom0's explorer opens). Archive actions
# via thunar-archive-plugin + xarchiver, and the custom actions "Copy to VM"
# and "Move to VM", which call vm-copy (rpc.nix; dom0 asks in rofi).
{
  config,
  lib,
  pkgs,
  noxVm,
  ...
}:
let
  enabled = (noxVm.apps.thunar or { }).enable or false || (noxVm.explorer or null) == "thunar";

  # Asks for the target VM, runs vm-copy and shows its error output on failure
  vmCopyAction =
    {
      name,
      title,
      flag ? "",
    }:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [ pkgs.zenity ];
      text = ''
        target=$(zenity --entry --title "${title}" \
          --text "Target VM for $# selected item(s):") || exit 0
        [ -n "$target" ] || exit 0
        if ! out=$(vm-copy ${flag} "$target" "$@" 2>&1); then
          zenity --error --no-markup --title "${title}" --text "$out"
        fi
      '';
    };

  copyToVm = vmCopyAction {
    name = "thunar-copy-to-vm";
    title = "Copy to VM";
  };
  moveToVm = vmCopyAction {
    name = "thunar-move-to-vm";
    title = "Move to VM";
    flag = "-m";
  };

  action =
    {
      id,
      name,
      icon,
      command,
      description,
    }:
    ''
      <action>
        <icon>${icon}</icon>
        <name>${name}</name>
        <submenu></submenu>
        <unique-id>${id}</unique-id>
        <command>${command} %F</command>
        <description>${description}</description>
        <range></range>
        <patterns>*</patterns>
        <startup-notify/>
        <directories/>
        <audio-files/>
        <image-files/>
        <other-files/>
        <text-files/>
        <video-files/>
      </action>
    '';
in
{
  config = lib.mkIf enabled {
    programs.thunar = {
      enable = true;
      # No thunar-volman: no automount in the VMs
      plugins = [ pkgs.thunar-archive-plugin ];
    };

    environment.systemPackages = [
      # Backend of the plugin's "Extract here" / "Create archive"
      pkgs.xarchiver
      # Thunar owns org.xfce.Thunar on its session bus; dom0's forwarded bus
      # (registry `dbus`) refuses that, so it runs on a bus of its own
      (lib.hiPrio (
        pkgs.writeShellScriptBin "thunar" ''
          exec ${pkgs.dbus}/bin/dbus-run-session -- ${config.programs.thunar.finalPackage}/bin/thunar "$@"
        ''
      ))
    ];

    # Thunar reads uca.xml via xfce_resource_lookup (XDG config dirs), so the
    # system-wide /etc/xdg/Thunar/uca.xml works and ~/.config/Thunar/uca.xml
    # still overrides it (a user file replaces these actions, not extends them)
    environment.etc."xdg/Thunar/uca.xml".text = ''
      <?xml version="1.0" encoding="UTF-8"?>
      <actions>
      ${
        action {
          id = "nox-copy-to-vm-1";
          name = "Copy to VM…";
          icon = "edit-copy";
          command = lib.getExe copyToVm;
          description = "Copy the selection to another VM (vm-copy)";
        }
      }${
        action {
          id = "nox-move-to-vm-2";
          name = "Move to VM…";
          icon = "go-next";
          command = lib.getExe moveToVm;
          description = "Move the selection to another VM (vm-copy -m)";
        }
      }</actions>
    '';

    xdg.mime.defaultApplications."inode/directory" = "thunar.desktop";
  };
}
