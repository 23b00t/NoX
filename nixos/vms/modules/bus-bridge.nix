# The VM's own session bus for its apps, with nox-bus-bridge carrying
# notifications and the tray to dom0's filtered bus (/tmp/ssh_dbus.sock;
# dom0's xdg-dbus-proxy still decides what passes, and lets nothing else
# through anyway). Wanted where an app needs more of the bus than dom0's
# filter gives: portals pass file descriptors (screencast.nix), and a
# browser (common-config `browser`) takes a name to get links handed to its
# running instance (Firefox/zen remoting only works over D-Bus; on dom0's
# bus a second start fails with "already running").
{
  lib,
  pkgs,
  config,
  inputs,
  vmRegistry,
  ...
}:
let
  vmName = lib.removeSuffix "-vm" (config.networking.hostName or "");
  vm = vmRegistry.byName.${vmName} or { };
  # dom0's filtered bus (registry `dbus`), else there is nothing to bridge
  dbus = vm != { } && (vm.enableHostDbusForward or true);
  package = inputs.nox.packages.${pkgs.stdenv.hostPlatform.system}.nox-screencast;
in
{
  options.services.nox-bus-bridge.enable = lib.mkOption {
    type = lib.types.bool;
    default = (config.services.common-config.browser or null) != null;
    defaultText = lib.literalExpression "config.services.common-config.browser != null";
    description = ''
      The VM's own session bus for apps started over RPC, with notifications
      and the tray bridged to dom0 (only with the registry field `dbus`; without
      it the apps use the own bus anyway). On for VMs with a browser and with
      `screenShare`.
    '';
  };

  config = lib.mkIf (config.services.nox-bus-bridge.enable && dbus) {
    systemd.user.services.nox-bus-bridge = {
      description = "Notifications and tray between the VM's session bus and dom0";
      wantedBy = [ "default.target" ];
      after = [ "dbus.socket" ];
      requires = [ "dbus.socket" ];
      serviceConfig = {
        ExecStart = "${package}/bin/nox-bus-bridge --local unix:path=%t/bus --remote unix:path=/tmp/ssh_dbus.sock";
        # dom0's side comes and goes with the relay
        Restart = "always";
        RestartSec = 2;
      };
    };

    # Apps started from dom0 wait for the bridge (their tray and
    # notifications go through it)
    services.nox-rpc.guest.apps.after = [ "nox-bus-bridge.service" ];
  };
}
