# `nox doctor`: smoke test of the running system on demand.
# The checks live in nox-cli (crates/nox-cli/src/doctor.rs); this module
# gives it its data (/etc/nox/registry.json `doctor`: per domain the unit,
# relay domain, wprs and its grants, D-Bus, sound, Tor, uplink, clipboard
# rule, Xen domain name and configured memory; the USB inventory) and the
# tools it calls.
{
  lib,
  pkgs,
  config,
  vmRegistry,
  ...
}:
let
  relayed = config.services.nox-relay.host.guests or { };
  imageDomains = config.services.xen-image-domains.domains or { };
  microvms = config.microvm.vms or { };

  # Registry entries this machine runs
  hosts = builtins.filter (h: microvms ? ${h.name} || imageDomains ? ${h.name}) (
    vmRegistry.vms ++ vmRegistry.imageDomains
  );
  unitOf = name: if imageDomains ? ${name} then "xen-image@${name}" else "microvm@${name}";

  # Same rule as vm-clip (home/vm-management/vm-gui.nix)
  clipPolicy = vm: vm.clipboard or "allow";
  listen = h: relayed.${h.name}.listen or { };
  serve = h: relayed.${h.name}.serve or { };

  # sys-usb's Xen domain, only on a machine with sys-usb (as `usb` below)
  hasSysUsb = (config.services.xen-usb.enable or false) && microvms ? sys-usb;
  usbDomain = (import ../../vms/usb-links.nix { inherit lib vmRegistry; }).domain;

  # Memory range in MiB as the microvm.nix xen runner sets it (boot size to
  # ceiling); null for a domain this machine does not run
  xenName =
    name:
    if imageDomains ? ${name} then
      imageDomains.${name}.domain
    else
      microvms.${name}.config.config.networking.hostName or "";
  memoryOf =
    name:
    if imageDomains ? ${name} then
      {
        min = imageDomains.${name}.memory;
        max = imageDomains.${name}.memory;
      }
    else if microvms ? ${name} then
      let
        m = microvms.${name}.config.config.microvm;
      in
      {
        min = if m.hotplugMem != 0 then m.mem + m.hotpluggedMem else m.mem - m.initialBalloonMem;
        max = m.mem + m.hotplugMem;
      }
    else
      null;
in
{
  programs.nox.registry.doctor = {
    domains = map (h: {
      inherit (h) name;
      unit = unitOf h.name;
      domain = if relayed ? ${h.name} then relayed.${h.name}.domain else "";
      wprs = listen h ? wprs;
      # wprs pixels over grant-shared memory (registry wprsSharedMemory)
      grants = (relayed.${h.name}.grants or null) != null;
      dbus = serve h ? dbus;
      # sound over the relay into the VM's own pipewire (dom0/vm-audio.nix,
      # vms/modules/wprs.nix); not image domains (their apps talk to dom0's
      # pulse server directly) nor VMs with a pulseaudio of their own (sys-usb)
      audio = serve h ? pulse && (microvms.${h.name}.config.config.services.pipewire.enable or false);
      # Tor gateway: the Whonix-Gateway image domain (update-all's name too)
      tor = imageDomains ? ${h.name} && h.name == "whonix-gateway";
      uplink = if h.nat or false then h.uplink or "sys-firewall" else "";
      clip = clipPolicy h;
      # nox doctor `memory <vm>`: Xen's size (xl list) against the config
      xen = xenName h.name;
      memory = memoryOf h.name;
    }) hosts;
    # USB (modules/xen-usb.nix, vms/usb-links.nix): sys-usb's controllers and
    # the registry inventory, compared with what sys-usb and `nox usb` report
    usb =
      if hasSysUsb then
        {
          domain = usbDomain;
          pci = vmRegistry.hardware.pci.devicePaths.usb or [ ];
          devices = map (d: {
            id = "${d.vendorId}:${d.productId}";
            inherit (d) name;
            owner = d.defaultOwner or "";
            allowed = d.allowedOwners or [ ];
          }) (vmRegistry.hardware.usb.devices or [ ]);
        }
      else
        null;
  };

  environment.systemPackages = [
    # what nox doctor calls besides systemd, journalctl, sudo/xl, nox-rpc
    # and pipewire's tools (wpctl, pw-dump: services.pipewire)
    pkgs.coreutils
    pkgs.gnugrep
    pkgs.procps
    pkgs.wl-clipboard
  ];
}
