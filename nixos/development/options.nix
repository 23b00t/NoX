# nox.dev: debugging and measuring aids for NoX itself, not part of the
# product. `nox.dev.enable = true` turns all of them on; each can be turned
# off on its own (`nox.dev.<aid>.enable = false`). Declarations only, so
# the options reference (nix/options-doc.nix) can read them.
{ lib, config, ... }:
let
  cfg = config.nox.dev;
  aid =
    description:
    lib.mkOption {
      type = lib.types.bool;
      default = cfg.enable;
      defaultText = lib.literalExpression "config.nox.dev.enable";
      inherit description;
    };
in
{
  options.nox.dev = {
    enable = lib.mkEnableOption "all of NoX's debugging and measuring aids (`nox.dev.*`)";

    timing.enable = aid ''
      Boot and RAM timing in the journal: dom0 memory samples (unit
      `nox-mem`), session start and new windows (user unit `nox-timing`),
      the end of the login tabs; the `nox-timing [-b N] [--mem]` report
      reads one boot.
    '';

    buildTiming.enable = aid ''
      `dom0-update` (`nox update`) prints the duration of each step
      ("dom0-update: timing …") and logs it to the journal
      (`journalctl -t dom0-update`). Without it `nox update` also hides the
      builder VMs' timing lines (`builder-build`, `builder-images`) in its
      output; the builders' own journals keep them (`journalctl -t
      builder-build` or `-t builder-images` in the VM).
    '';

    xenTrace.enable = aid ''
      Xen trace logging and a report of the boot entries on rebuild:
      `virtualisation.xen.trace` (Xen parameters `loglvl=all
      guest_loglvl=all`, xenstored and xenconsoled trace) and
      `virtualisation.xen.boot.builderVerbosity = "info"` (diff of the
      changed generations when the boot entries are written). The guest
      consoles are then written to dom0's disk in `/var/log/xen/console/`,
      including what is typed and printed in a console login; xenstored logs
      at debug level to `/var/log/xen/xenstored.log`. Turn it on only on test
      and development systems. The Xen parameters are boot parameters: a
      change takes effect after the rebuild and a reboot (xenconsoled and
      xenstored read the trace variables when they start). Turning it off
      deletes no existing logs.
    '';

    e2e = {
      enable = aid ''
        `nox test`: end-to-end checks of the running system after an
        update or a large change (scenarios: `nox test --list`). It drives the
        live desktop: starts and stops the test VMs (`vms`), opens windows,
        compares screenshots with the needles (`needles`) and overwrites
        dom0's clipboard for a moment (saved and written back). Copies from the
        first to the second test VM are allowed without dom0's question.
        Run it only on a test machine.
      '';
      vms = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [
          "disp"
          "disp-office"
        ];
        description = "Up to two VMs of this machine that nox test may start, stop and fill with test files and clipboard text: use throwaway VMs (disposables). Without them only update-state runs; clipboard and copy need two.";
      };
      needles = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        example = lib.literalExpression "./tests/e2e/hp";
        description = "Directory with this machine's reference screenshots (`<name>.png`, taken with `nox test --record`); they depend on the screen, the theme and the fonts, so they live in the machine's config. null: screenshot steps fail until recorded.";
      };
      webcam = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.submodule {
            options = {
              device = lib.mkOption {
                type = lib.types.str;
                description = "USB device name in the registry (`nox usb list`).";
              };
              vm = lib.mkOption {
                type = lib.types.str;
                description = "VM the camera may go to (its allowedOwners).";
              };
            };
          }
        );
        default = null;
        example = {
          device = "webcam";
          vm = "chat";
        };
        description = "Camera for the webcam scenario: attached to `vm` and detached again; the VM's run state and the camera's owner are restored. null: the scenario is skipped.";
      };
    };
  };
}
