# sys-audio: the audio domain (Qubes "sys-audio"; test phase,
# nox.audio.domain). Every VM's pulse tunnels (vms/modules/wprs.nix) reach
# the pulse servers here instead of dom0's, over a vchan of their own
# (relay.nix `peers`, ids from dom0/audio-domain.nix):
#
#   app VM pipewire ──pulse tunnel──▶ sys-audio nox-pulse-vm / -mic
#   (dom0/vm-audio.nix, the same two servers: playback only, recording only)
#   ──▶ sys-audio's PipeWire ──▶ sys-audio:     one pulse tunnel to dom0
#                              ──▶ sys-audio-pci: the sound card (ALSA)
#
# So dom0 parses at most sys-audio's stream, never an app VM's. With
# `sys-audio` dom0 keeps the card, its driver and echo cancellation, and
# its microphone switch (`nox mic`) gates what reaches sys-audio; with
# `sys-audio-pci` the card, echo cancellation and the switch (audio-mic,
# from dom0's `nox mic`) live here.
{
  config,
  lib,
  pkgs,
  vmRegistry,
  ...
}:
let
  pci = vmRegistry.audioDomain == "sys-audio-pci";
  clients = builtins.filter (vm: (vm.audiovm or null) == "sys-audio") vmRegistry.vms;
  mkPciDevice = path: {
    bus = "pci";
    inherit path;
  };
  sc = "${config.systemd.package}/bin/systemctl";
in
{
  imports = [
    ../modules/net-config.nix
    ../modules/common-config.nix
    # The VMs' two pulse servers (and, with the card, echo cancellation)
    ../../dom0/vm-audio.nix
  ];

  config = lib.mkMerge [
    {
      networking.hostName = "sys-audio-vm";

      microvm = {
        hypervisor = "xen";
        mem = 768;
        vcpu = 2;
      };

      services = {
        net-config = {
          enable = true;
          index = 24;
        };
        common-config = {
          enable = true;
          withDefaultPkgs = false;
        };

        # One vchan per VM: connects to the VM's offer (its nox-relay-audio),
        # the id from dom0 (nox-audio/<vm>); its tunnels land in the servers
        nox-relay.peers = lib.listToAttrs (
          map (
            vm:
            lib.nameValuePair "audio-${vm.name}" {
              role = "client";
              peerKey = "nox-audio/${vm.name}";
              path = "data/nox-relay-audio";
              serve = {
                pulse = "/run/user/1000/nox-pulse-vm/native";
              }
              // lib.optionalAttrs (vm.microphone or false) {
                pulse-mic = "/run/user/1000/nox-pulse-mic/native";
              };
            }
          ) clients
        );
        # (also set by vchan-relay.nix when this VM is a client of the other domain)
        nox-relay.xenPackage = lib.mkDefault config.microvm.xen.package;

        nox-rpc.guest.handlers = {
          # dom0's `nox mic on|off|status` with the card here (sys-audio-pci)
          audio-mic = ''
            if [ "$source" != dom0 ]; then
              echo "error: only dom0"
              exit 1
            fi
            IFS= read -r verb || verb=""
            export XDG_RUNTIME_DIR="/run/user/$(id -u)"
            case "$verb" in
              on) ${sc} --user start nox-pulse-mic.service && echo on ;;
              off) ${sc} --user stop nox-pulse-mic.service && echo off ;;
              status) if ${sc} --user is-active --quiet nox-pulse-mic.service; then echo on; else echo off; fi ;;
              *) echo "error: on|off|status"; exit 1 ;;
            esac
          '';
          # Volume of the card (sys-audio-pci; dom0's gui-audio forwards here)
          audio-ctl = ''
            if [ "$source" != dom0 ]; then
              echo "error: only dom0"
              exit 1
            fi
            IFS= read -r verb || verb=""
            export XDG_RUNTIME_DIR="/run/user/$(id -u)"
            w=${pkgs.wireplumber}/bin/wpctl
            case "$verb" in
              volume-up) $w set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+ ;;
              volume-down) $w set-volume @DEFAULT_AUDIO_SINK@ 5%- ;;
              mute) $w set-mute @DEFAULT_AUDIO_SINK@ toggle ;;
              mic-mute) $w set-mute @DEFAULT_AUDIO_SOURCE@ toggle ;;
              mic-up) $w set-volume -l 1 @DEFAULT_AUDIO_SOURCE@ 5%+ ;;
              mic-down) $w set-volume @DEFAULT_AUDIO_SOURCE@ 5%- ;;
              get-volume) exec $w get-volume @DEFAULT_AUDIO_SINK@ ;;
              get-mic) exec $w get-volume @DEFAULT_AUDIO_SOURCE@ ;;
              *) echo "error: unknown verb"; exit 1 ;;
            esac
            echo ok
          '';
        };
      };

      environment.systemPackages = [ pkgs.wireplumber ];
    }

    # dom0 keeps the card: its servers forward to dom0 (wprs.nix's tunnels);
    # the recording server always runs, dom0's `nox mic` decides whether
    # anything reaches it; no echo cancellation here (dom0 has it)
    (lib.mkIf (!pci) {
      nox.audio.echoCancel = false;
      systemd.user.services.nox-pulse-mic.wantedBy = [ "default.target" ];
    })

    # The card: ALSA here, no tunnel to dom0, recording off after every boot
    # (nox mic on in dom0). SOF: newer Intel laptops' DSP (digital mics)
    (lib.mkIf pci {
      microvm.devices = map mkPciDevice (vmRegistry.hardware.pci.devicePaths.audio or [ ]);
      services.pipewire = {
        alsa.enable = true;
        extraConfig.pipewire."90-nox-dom0" = lib.mkForce { };
      };
      hardware.firmware = [ pkgs.sof-firmware ];
    })
  ];
}
