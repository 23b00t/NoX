# Audio domain (Qubes sys-audio; test phase): with `nox.audio.domain =
# "sys-audio"` or "sys-audio-pci" every VM's sound goes to sys-audio (NoX
# vms/sys-audio) over a vchan straight between the two guests (relay.nix
# `peers`, vms/modules/vchan-relay.nix `peers.audio`); dom0's relay serves
# their pulse no longer (xen-dom0.nix `audioHere`).
# - sys-audio: dom0 keeps the sound card, its driver, PipeWire and echo
#   cancellation (dom0/vm-audio.nix); its pulse servers only take
#   sys-audio's one stream (playback, and the microphone while `nox mic on`).
# - sys-audio-pci: the sound card (hardware pciDevicePaths.audio) belongs to
#   sys-audio, dom0 runs no PipeWire; `nox mic on|off` switches sys-audio's
#   recording server (the unit nox-pulse-mic here is its switch).
# dom0's part: the domain ids (as for sys-gui: a guest cannot look another
# domain's id up) at /local/domain/<vm>/nox-audio/peer and
# /local/domain/<sys-audio>/nox-audio/<vm>, rewritten after a restart.
{
  config,
  lib,
  pkgs,
  vmRegistry,
  ...
}:
let
  mode = vmRegistry.audioDomain;
  pci = mode == "sys-audio-pci";
  clients = map (vm: vm.name) (
    builtins.filter (vm: (vm.audiovm or null) == "sys-audio") vmRegistry.vms
  );
  xen = config.virtualisation.xen.package;
  rpc = "${config.services.nox-rpc.package}/bin/nox-rpc";

  publish = pkgs.writeShellScript "nox-audio-domain" ''
    set -u
    PATH=${
      lib.makeBinPath [
        xen
        pkgs.coreutils
      ]
    }
    declare -A last=()
    # key <domid> <key> <value>: written by dom0, readable by that domain only
    key() {
      xenstore-write "/local/domain/$1/$2" "$3" &&
        xenstore-chmod "/local/domain/$1/nox-audio" n0 "r$1" &&
        xenstore-chmod "/local/domain/$1/$2" n0 "r$1"
    }
    while true; do
      declare -A id=()
      while read -r name domid _; do
        [[ "$domid" =~ ^[0-9]+$ ]] && id[$name]="$domid"
      done < <(xl list 2>/dev/null)
      audio="''${id[sys-audio-vm]:-}"
      for vm in ${lib.escapeShellArgs clients}; do
        dom="''${id[$vm-vm]:-}"
        state="$audio:$dom"
        [ "''${last[$vm]:-}" = "$state" ] && continue
        if [ -z "$audio" ] || [ -z "$dom" ]; then
          last[$vm]="$state"
          continue
        fi
        if key "$dom" nox-audio/peer "$audio" && key "$audio" "nox-audio/$vm" "$dom"; then
          echo "$vm ($dom) <-> sys-audio ($audio)"
          last[$vm]="$state"
        fi
      done
      sleep 2
    done
  '';

  # sys-audio-pci: `nox mic on|off|status` (crates/nox-cli: the user unit
  # nox-pulse-mic) switches sys-audio's recording server; the unit runs
  # while it is on
  wpctl = pkgs.writeShellScriptBin "wpctl" ''
    case "$*" in
      "set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+") verb=volume-up ;;
      "set-volume @DEFAULT_AUDIO_SINK@ 5%-") verb=volume-down ;;
      "set-mute @DEFAULT_AUDIO_SINK@ toggle") verb=mute ;;
      "set-mute @DEFAULT_AUDIO_SOURCE@ toggle") verb=mic-mute ;;
      "set-volume -l 1 @DEFAULT_AUDIO_SOURCE@ 5%+") verb=mic-up ;;
      "set-volume @DEFAULT_AUDIO_SOURCE@ 5%-") verb=mic-down ;;
      "get-volume @DEFAULT_AUDIO_SINK@") verb=get-volume ;;
      "get-volume @DEFAULT_AUDIO_SOURCE@") verb=get-mic ;;
      *)
        echo "wpctl in dom0: the sound card is sys-audio's, only the desktop's calls" >&2
        exit 2
        ;;
    esac
    out="$(printf '%s\n' "$verb" | ${rpc} --dom0 audio-ctl sys-audio)" || exit 1
    case "$verb" in get-*) echo "$out" ;; esac
    [[ "$out" != error* ]]
  '';

  micSwitch = verb: ''
    printf '%s\n' ${verb} | ${rpc} --dom0 audio-mic sys-audio
  '';
in
{
  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = mode == "dom0" || vmRegistry.byName ? sys-audio;
          message = "NoX: nox.audio.domain = \"${mode}\" needs the VM sys-audio (nox.infra.sys-audio, enabled by it; vms.sys-audio.enable must not be false on this machine).";
        }
        {
          assertion = !pci || (vmRegistry.hardware.pci.devicePaths.audio or [ ]) != [ ];
          message = "NoX: nox.audio.domain = \"sys-audio-pci\" needs the sound card's PCI functions in the machine's hardware (pciDevicePaths.audio, e.g. [ \"0000:00:1f.3\" ]; `lspci -nn | grep -i audio`).";
        }
      ];
    }

    (lib.mkIf (mode != "dom0") {
      systemd.services.nox-audio-domain = {
        description = "Domain ids for the audio domain (sys-audio)";
        wantedBy = [ "multi-user.target" ];
        # sys-audio comes with the boot (the machine's autostart list is its own)
        wants = [ "microvm@sys-audio.service" ];
        serviceConfig = {
          ExecStart = publish;
          Restart = "always";
          RestartSec = 2;
        };
      };
    })

    (lib.mkIf pci {
      # The sound card is sys-audio's: no PipeWire, no pulse servers in dom0
      services.pipewire.enable = lib.mkForce false;
      # The desktop's volume calls (keys, waybar, gui-domain's gui-audio)
      # reach sys-audio's card: the same words, as its fixed verbs
      environment.systemPackages = [ wpctl ];
      systemd.user.services.nox-pulse-mic = {
        description = "VMs may record (sys-audio's recording server, nox mic)";
        serviceConfig = {
          ExecStart = pkgs.writeShellScript "nox-mic-on" ''
            ${micSwitch "on"}
            exec ${pkgs.coreutils}/bin/sleep infinity
          '';
          ExecStop = pkgs.writeShellScript "nox-mic-off" (micSwitch "off");
        };
      };
    })
  ];
}
