# nox printers (nox-cli src/printers.rs): find the IPP printers in the local
# network. sys-net names its networks (rpc `lan`), sys-print scans them on TCP 631 and asks each
# hit for name and model (rpc `printers`, vms/sys-print). In a terminal: a
# list; `--menu` (menu entry "Find printers"): rofi, the chosen printer's
# address goes into vm-clip's store (paste with Mod+Alt+V into a VM, e.g.
# for `vm-print <ip> <file>`) and into dom0's clipboard. Starts sys-print
# when it isn't running (polkit allows the registry's units); it keeps
# running for printing.
{
  lib,
  vmRegistry,
  ...
}:
lib.mkIf (vmRegistry.byName ? sys-print) {
  nox.desktopEntries.nox-printers = {
    name = "Find printers";
    genericName = "Network printers and their IP";
    exec = "nox printers --menu";
    icon = "printer";
    categories = [ "Settings" ];
    terminal = false;
    type = "Application";
  };
}
