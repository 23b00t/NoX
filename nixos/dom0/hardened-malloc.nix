# Hardened allocator for the dom0 services in C that handle guest data:
# graphene's hardened_malloc (light variant) per
# unit through LD_PRELOAD, not system-wide. pipewire and pipewire-pulse
# (the VMs' streams end there), the VMs' pulse servers (nox-pulse-vm/mic,
# vm-audio.nix: they parse the guests' pulse protocol), xenconsoled (the
# guests' console output) and the qdisk qemu. Not xenstored: it cannot be
# restarted without a reboot, so it is left for a test after one
{ lib, pkgs, ... }:
let
  environment.LD_PRELOAD = "${pkgs.graphene-hardened-malloc}/lib/libhardened_malloc-light.so";
in
{
  systemd.user.services =
    lib.genAttrs
      [
        "pipewire"
        "pipewire-pulse"
        "nox-pulse-vm"
        "nox-pulse-mic"
      ]
      (_: {
        inherit environment;
      });

  systemd.services =
    lib.genAttrs
      [
        "xenconsoled"
        "xen-qemu-dom0-disk-backend"
      ]
      (_: {
        inherit environment;
      });
}
