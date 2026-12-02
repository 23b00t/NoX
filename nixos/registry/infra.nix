# NoX's infrastructure VMs (driver domains and helpers, modules in
# ../vms/<name>): sys-net, sys-usb and sys-firewall come with every NoX
# machine, the others when the user enables them (`nox.infra.<name>.enable`).
# Their entries in nox.vms are defaults (mkDefault): the user's vms.nix
# overrides any field. They have no role; definitions.nix gives them their
# NoX module.
{ config, lib, ... }:
let
  cfg = config.nox.infra;
  noCopy = {
    incoming = "deny";
    outgoing = "deny";
  };
  vms = {
    sys-net = {
      index = 253;
      short = "sn";
      label = "sys";
      storeGroup = "sys";
      autostart = true;
      uplink = null;
      disposable = true;
      # network applet in the tray (and in the app menu)
      apps.nm-applet.tray = true;
      # paste in (e.g. a WLAN key from vault) without a question, copying
      # out asks
      clipboard = "ask";
    };
    sys-usb = {
      index = 23;
      short = "su";
      label = "sys";
      storeGroup = "sys";
      uplink = null;
      disposable = true;
      explorer = true;
    };
    # Firewall between the VMs and sys-net (Qubes model, driver domain):
    # serves `vm-fw` for every VM with the default uplink; routed to sys-net
    # without NAT; isolation, egress lists, DNS resolver
    sys-firewall = {
      index = 33;
      short = "sf";
      label = "sys";
      storeGroup = "sys";
      autostart = true;
      uplink = "sys-net";
      disposable = true;
      githubAgent = false;
      dbus = false;
    };
    # VPN gateway (killswitch) for VMs with `uplink = "sys-vpn"`; its own
    # uplink goes to sys-firewall. Provider configs come in by vm-copy
    sys-vpn = {
      index = 30;
      short = "sv";
      label = "sys";
      storeGroup = "sys";
      disposable = true;
      githubAgent = false;
    };
    # Print driver domain: CUPS with driverless queues, PDFs come in over RPC
    # (`vm-print`), network only to LAN printers (its rule lives in sys-net)
    sys-print = {
      index = 26;
      short = "sp";
      label = "sys";
      storeGroup = "sys";
      uplink = "sys-net";
      # holds no user data: print jobs only
      copy = noCopy;
      githubAgent = false;
      dbus = false;
    };
    # GUI domain (Qubes sys-gui, compromise variant, test phase;
    # nox.gui.domain = "sys-gui" enables it): the desktop (niri, waybar, …)
    # with the wprsc of every VM, software rendering; dom0 keeps the GPU and
    # shows it full screen (dom0/gui-domain.nix). No network, no user data
    sys-gui = {
      index = 22;
      # before the session: dom0 shows nothing else
      autostart = true;
      short = "sg";
      label = "sys";
      # It sees every window of its VMs: built by the sys builder only
      storeGroup = "sys";
      uplink = null;
      disposable = true;
      githubAgent = false;
      dbus = false;
      clipboard = "deny";
      copy = noCopy;
    };
    # Audio domain (Qubes sys-audio, test phase; nox.audio.domain = "sys-audio"
    # or "sys-audio-pci" enables it): the VMs' pulse servers, mixing and
    # the microphone; one stream to dom0, or the sound card itself (-pci).
    # No network, no user data
    sys-audio = {
      index = 24;
      short = "sa";
      label = "sys";
      storeGroup = "sys";
      uplink = null;
      disposable = true;
      # its own recording comes from dom0 (sys-audio: while `nox mic on`)
      microphone = true;
      githubAgent = false;
      dbus = false;
      clipboard = "deny";
      copy = noCopy;
    };
    # Ad-hoc disposable (`nox disp`): empty on every start
    disp = {
      index = 31;
      short = "d";
      disposable = true;
      githubAgent = false;
      dbus = false;
    };
    # Disposable for `nox backup`: holds the backup disk, no network
    disp-backup = {
      index = 32;
      short = "db";
      label = "sys";
      storeGroup = "sys";
      uplink = null;
      disposable = true;
      githubAgent = false;
      dbus = false;
      clipboard = "deny";
      copy = noCopy;
    };
    # Remote builder for dom0-update; dom0 logs in with the user's key
    # (`hostSSHKey` in the user's vms.nix)
    builder = {
      index = 25;
      short = "b";
      label = "sys";
      githubAgent = false;
      dbus = false;
      # a build VM sees untrusted code and has no GUI: no clipboard
      clipboard = "deny";
      memPriority = 10;
      # Boots with 12 GB, grows up to 16 GB (evaluating a dom0 configuration
      # peaks at ~6.6 GB); max-jobs follows memoryMax (vms/builder)
      memory = 12288;
      memoryMax = 16384;
      # Store overlay (new store paths) in MB: the machine's closure (a
      # desktop dom0 ~60 GB) plus what a build adds before the old system is collected
      store.size = 100000;
      # nothing in by nox-rpc copy (the build VM sees untrusted code); out
      # asks, for the installer ISO (dom0-update --iso <vm>: dom0's own
      # call, no question)
      copy = noCopy // {
        outgoing = "ask";
      };
    };
    # Group builders (builder-apps, builder-desktop, …): nox.builders
    # (builders.nix)
  };
  core = [
    "sys-net"
    "sys-usb"
    "sys-firewall"
  ];
in
{
  options.nox.infra = lib.mapAttrs (name: _: {
    enable = lib.mkOption {
      type = lib.types.bool;
      default =
        builtins.elem name core
        || (name == "sys-gui" && config.nox.gui.domain != "dom0")
        || (name == "sys-audio" && config.nox.audio.domain != "dom0");
      description = "NoX's ${name} VM (module nixos/vms/${name}).";
    };
  }) vms;

  config.nox.vms = lib.mapAttrs (
    name: fields: lib.mkIf cfg.${name}.enable (lib.mapAttrsRecursive (_: lib.mkDefault) fields)
  ) vms;
}
