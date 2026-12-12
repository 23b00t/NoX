# nox.dev.e2e: `nox test` in dom0 (the CLI execs nox-test: e2e/nox-test.sh, e2e/scenarios).
{
  lib,
  pkgs,
  config,
  vmRegistry,
  ...
}:
let
  cfg = config.nox.dev.e2e;
  imageDomains = config.services.xen-image-domains.domains or { };

  # The domains nox-autostart starts (as autostartUnits in dom0/xen-dom0.nix)
  autostart =
    map (n: "microvm@${n}.service") (
      builtins.filter (n: config.microvm.vms ? ${n}) (config.microvm.autostart or [ ])
    )
    ++ map (n: "xen-image@${n}.service") (
      builtins.attrNames (
        lib.filterAttrs (
          n: d: d.autostart && builtins.elem n (map (i: i.name) vmRegistry.imageDomains)
        ) imageDomains
      )
    );

  configFile = pkgs.writeText "nox-test.json" (
    builtins.toJSON {
      inherit (cfg) vms;
      inherit (cfg) webcam;
      inherit autostart;
      needles = if cfg.needles == null then null else "${cfg.needles}";
    }
  );

  # Sourced by nox-test, which defines their helpers and variables
  scenarios = pkgs.runCommand "nox-test-scenarios" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
    cp -r ${./e2e/scenarios} $out
    shellcheck -s bash -e SC2154,SC2034 $out/*.sh
  '';

  noxTest = pkgs.writeShellApplication {
    name = "nox-test";
    # niri, nox, nox-rpc, sudo/xl and systemctl from the system
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      gnugrep
      gnused
      gst_all_1.gstreamer
      imagemagick
      jq
      pipewire
      procps
      wl-clipboard
    ];
    # pipewiresrc, fpsdisplaysink (debugutilsbad)
    text = ''
      export GST_PLUGIN_SYSTEM_PATH_1_0=${
        lib.makeSearchPath "lib/gstreamer-1.0" [
          pkgs.gst_all_1.gstreamer.out
          pkgs.gst_all_1.gst-plugins-base
          pkgs.gst_all_1.gst-plugins-bad
          pkgs.pipewire
        ]
      }
    ''
    + builtins.replaceStrings [ "@scenarios@" "@config@" ] [ "${scenarios}" "${configFile}" ] (
      builtins.readFile ./e2e/nox-test.sh
    );
  };
in
{
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.all (vm: config.microvm.vms ? ${vm}) cfg.vms && builtins.length cfg.vms <= 2;
        message = "nox.dev.e2e.vms: at most two VMs of this machine (${lib.concatStringsSep ", " cfg.vms}).";
      }
    ];
    environment.systemPackages = [ noxTest ];

    # Copies from the first test VM to the second need no question (copy
    # scenario); only this pair and direction, before the registry's rules
    services.nox-rpc.host.policy = lib.mkIf (builtins.length cfg.vms == 2) (
      lib.mkBefore [
        {
          service = "copy";
          source = builtins.elemAt cfg.vms 0;
          target = builtins.elemAt cfg.vms 1;
          action = "allow";
        }
      ]
    );
  };
}
