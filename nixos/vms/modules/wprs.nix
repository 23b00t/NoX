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
  # Window pixels through grant-shared memory from nox-relay's broker
  # (vms/modules/vchan-relay.nix), registry `wprsSharedMemory`
  grants =
    config.microvm.hypervisor == "xen" && (vmRegistry.byName.${vmName}.wprsSharedMemory or true);
  # The fleet's theme (registry nox.theme), the same as dom0's desktop
  theme = import ../../desktop/theme.nix {
    inherit lib;
    inherit (vmRegistry) theme;
  };
  # vm-clip-helper: explicit copy/paste via dom0's vm-clip, the selection
  # itself is not synced with dom0 (wprsd --selection-sync false)
  clipboard = import ../../modules/wprs-clipboard.nix { inherit pkgs; };
in
{
  imports = [
    {
      options.nox.wprs.xwayland = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether wprsd starts its Xwayland. false: wprsd runs with `--enable-xwayland false`, so X11 apps do not work over wprs.";
      };
    }
  ];

  # wprs from our fork, the same build as dom0 (modules/wprs-overlay.nix)
  nixpkgs.overlays = [ (import ../../modules/wprs-overlay.nix { inherit inputs; }) ];

  systemd.user.services.wprsd = {
    description = "wprsd instance";
    after = [ "network.target" ];
    serviceConfig = {
      Type = "simple";
      Environment = [
        "PATH=/run/current-system/sw/bin"
        "RUST_BACKTRACE=1"
      ];
      # Frame callbacks come from a wprsd timer (1/framerate - 2 ms after each
      # commit, default 60): Firefox got ~50 fps and dropped a third of a
      # 60 fps video; with 120 about 10-20 % (2026-10-18, README Known issues)
      # No clipboard sync with dom0, explicit copy/paste via vm-clip;
      # wl-copy/wl-paste in the VM through wlr-data-control
      ExecStart =
        "/run/current-system/sw/bin/wprsd --framerate 120 --selection-sync false --data-control true"
        + lib.optionalString grants " --xen-grant-socket /run/wprs-grants.sock"
        + lib.optionalString (!config.nox.wprs.xwayland) " --enable-xwayland false";
    };
    wantedBy = [ "default.target" ];
  };

  environment = {
    systemPackages = [
      pkgs.wprs
      pkgs.xwayland
      clipboard.helper
      # Real wl-copy/wl-paste against wprsd (nvim, yazi, ...); replaces the old
      # fake that wrote to /tmp/fake-clipboard
      pkgs.wl-clipboard
      # Terminal for `nox run <vm> foot`, configured like dom0's foot
      pkgs.foot
    ];
    etc."xdg/foot/foot.ini".text = lib.generators.toINI { } theme.foot;
    # mpv plays through the PipeWire below (services.pipewire)
    etc."mpv/mpv.conf".text = lib.mkBefore ''
      ao=pipewire
    '';
  };

  systemd = {
    # An old copy of the unit in the home (chat, from before it was a system
    # unit) shadowed this one, without the clipboard isolation (2026-10-16)
    tmpfiles.rules = [
      "r /home/user/.config/systemd/user/default.target.wants/wprsd.service"
      "r /home/user/.config/systemd/user/wprsd.service"
    ];
    # PipeWire starts with the user manager (Sound below)
    user.services.pipewire = lib.mkIf config.services.pipewire.enable {
      wantedBy = [ "default.target" ];
      # Tunnel retries warn every second: errors only
      environment.PIPEWIRE_DEBUG = "2,mod.pulse-tunnel:1";
    };
  };

  # The fonts foot.ini names (theme.nix), also in VMs without common-config
  # (steam: foot fell back to DejaVu Sans, not monospace)
  fonts.packages = [
    pkgs.nerd-fonts.fira-code
    (import ../../desktop/symbols-font.nix { inherit pkgs; })
    pkgs.noto-fonts-color-emoji
  ];

  # Sound (2026-10-30, Xen: over nox-relay, vms/modules/vchan-relay.nix):
  # apps talk to the VM's own pipewire (pulse or native). It starts with
  # the user manager (linger), not by socket activation: the first client
  # (paplay after `countdown`, 2026-12-02) asked for the default sink before
  # the tunnel to dom0 was up and failed with "No such entity".
  # A pulse-tunnel sink sends a buffered stream over the relay to dom0,
  # which only plays it (dom0/vm-audio.nix); with the registry field
  # `microphone` a tunnel source records from dom0 while `nox mic on` there
  # (otherwise it retries, the relay logs that once). mpv speaks pipewire
  # natively: through pulse it dropped frames (2026-10-29). Not in VMs
  # with a pulseaudio of their own (sys-usb: Bluetooth audio)
  services.pipewire =
    lib.mkIf (config.microvm.hypervisor == "xen" && !config.services.pulseaudio.enable)
      {
        enable = true;
        # Tunnel recovery tore down its own new connection every second
        package = pkgs.pipewire.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [ ./pipewire-pulse-tunnel-recovery.patch ];
        });
        pulse.enable = true;
        wireplumber.enable = true;
        alsa.enable = lib.mkDefault false;
        extraConfig.pipewire."90-nox-dom0" = {
          "context.modules" =
            let
              tunnel = mode: address: name: description: {
                name = "libpipewire-module-pulse-tunnel";
                args = {
                  "tunnel.mode" = mode;
                  "pulse.server.address" = address;
                  "pulse.latency" = 200;
                  "reconnect.interval.ms" = 1000;
                  "audio.rate" = 48000;
                  "audio.channels" = 2;
                  "audio.position" = [
                    "FL"
                    "FR"
                  ];
                  "node.name" = name;
                  "node.description" = description;
                };
              };
            in
            [ (tunnel "sink" "unix:/tmp/wprs-pulse" "nox-dom0" "dom0") ]
            ++ lib.optional (vmRegistry.byName.${vmName}.microphone or false) (
              tunnel "source" "unix:/tmp/wprs-pulse-mic" "nox-dom0-mic" "dom0 microphone"
            );
        };
      };
}
