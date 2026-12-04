# Experiments, off by default (qemu out of dom0)
{ config, lib, ... }:
{
  options.nox.experimental.noDom0Qemu = lib.mkEnableOption ''
    dom0 without its own qemu (xen-qemu-dom0-disk-backend, masked). It serves
    qdisk/vkbd/vfb backends for frontends in dom0 itself (`xl block-attach 0
    …` of a qcow image, pygrub); NoX gives dom0 none and the VMs' disks go
    through blkback (vbd), the HVM guests' vkbd through their own device
    model. Takes effect at the next boot (the unit refuses a manual stop)
  '';

  config = lib.mkIf config.nox.experimental.noDom0Qemu {
    systemd.services.xen-qemu-dom0-disk-backend.enable = false;
  };
}
