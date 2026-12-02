# Sound for the VMs (2026-10-30): every wprs VM runs its own pipewire, a
# pulse-tunnel sink sends a buffered stream over the relay (service `pulse`)
# to dom0; VMs with the registry field `microphone` also get a tunnel source
# (service `pulse-mic`). dom0 answers with two pulse servers of their own
# instead of its pipewire-pulse (user services, clients of dom0's pipewire):
# - nox-pulse-vm: playback only, for every VM
# - nox-pulse-mic: recording only, runs only while `nox mic on` (off after
#   every boot); stopping it ends running recordings
# Each server blocks the other direction for every client: pulse.rules
# match client properties, which the client may set itself, so the rule
# matches a key the server sets on accept (pulse.server.type) with a regex
# for any value; quirks stay set whatever the client sends later
# (protocol-pulse, pipewire 1.6). No module loading, no D-Bus name.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  inherit (config.services.pipewire) package;

  # Each server keeps a device of its own in front of the default one, and
  # every pulse stream goes to it (stream.rules; only pulse streams carry
  # pulse.corked). Without it, when the default sink went away and came
  # back (wireplumber restarting its ALSA monitor on a session change in
  # dom0; sys-audio's tunnel to dom0 down at boot or while dom0's server
  # restarts), every later tunnel stream failed 1 s after connecting ("No
  # data") until the server was restarted (hp, 2026-12-01). The loopback's
  # other end follows the default device and is passive: the sink only runs
  # while a VM plays, the microphone only opens while a VM records
  loopback = {
    vm = {
      target = "nox-vm-out";
      module = ''
        { name = libpipewire-module-loopback
            args = {
                node.description = "VMs"
                audio.position = [ FL FR ]
                capture.props = { node.name = "nox-vm-out" media.class = "Audio/Sink" }
                playback.props = { node.name = "nox-vm-out.output" node.passive = true }
            }
        }
      '';
    };
    mic = {
      target = "nox-vm-in";
      module = ''
        { name = libpipewire-module-loopback
            args = {
                node.description = "VMs' microphone"
                audio.position = [ FL FR ]
                capture.props = { node.name = "nox-vm-in.input" node.passive = true }
                playback.props = { node.name = "nox-vm-in" media.class = "Audio/Source" }
            }
        }
      '';
    };
  };

  conf =
    name: quirk:
    pkgs.writeText "nox-pulse-${name}.conf" ''
      context.properties = { }
      context.spa-libs = {
          audio.convert.* = audioconvert/libspa-audioconvert
          support.*       = support/libspa-support
      }
      context.modules = [
          { name = libpipewire-module-rt
              args = { nice.level = -11 rtportal.enabled = false }
              flags = [ ifexists nofail ]
          }
          { name = libpipewire-module-protocol-native }
          { name = libpipewire-module-client-node }
          { name = libpipewire-module-adapter }
          { name = libpipewire-module-metadata }
          ${loopback.${name}.module}
          { name = libpipewire-module-protocol-pulse args = { } }
      ]
      pulse.properties = {
          server.address = [ "unix:/run/user/1000/nox-pulse-${name}/native" ]
          server.dbus-name = ""
          pulse.allow-module-loading = false
      }
      pulse.rules = [
          {   matches = [ { pulse.server.type = "~.*" } ]
              actions = { quirks = [ ${quirk} ] }
          }
      ]
      stream.rules = [
          {   matches = [ { pulse.corked = "~.*" } ]
              actions = { update-props = { target.object = "${loopback.${name}.target}" } }
          }
      ]
    '';

  service = name: description: quirk: {
    inherit description;
    # After wireplumber (the default device itself: see loopback above)
    after = [
      "pipewire.service"
      "wireplumber.service"
    ];
    wants = [
      "pipewire.service"
      "wireplumber.service"
    ];
    serviceConfig = {
      ExecStart = "${package}/bin/pipewire -c ${conf name quirk}";
      # the socket's directory, gone when the server stops
      RuntimeDirectory = "nox-pulse-${name}";
      Restart = "on-failure";
    };
  };
in
{
  # Off in sys-audio when dom0 keeps the sound card (it cancels the echo
  # there, next to the hardware)
  options.nox.audio.echoCancel = lib.mkOption {
    type = lib.types.bool;
    default = true;
    internal = true;
    description = "Echo cancellation on the default source (where the sound card is).";
  };

  config = lib.mkIf config.services.pipewire.enable {
    # Echo cancellation in dom0 (2026-11-24): with speakers the far end heard
    # itself. The apps' own WebRTC AEC sits in the VM behind two pulse
    # tunnels (~2x200 ms, drifting clocks) and loses track of the echo.
    # Here the reference is the default sink's monitor (monitor.mode: what
    # really goes to the speakers, every VM and dom0), with a short, fixed
    # delay to the mic. The cleaned source becomes the default source
    # (priority.session above the ALSA nodes), so nox-pulse-mic and dom0
    # apps record from it. The capture stream is passive: the mic only
    # opens while someone records.
    services.pipewire.extraConfig.pipewire."60-nox-echo-cancel" = lib.mkIf config.nox.audio.echoCancel {
      "context.modules" = [
        {
          name = "libpipewire-module-echo-cancel";
          args = {
            "library.name" = "aec/libspa-aec-webrtc";
            "monitor.mode" = true;
            "capture.props"."node.name" = "nox-echo-cancel-capture";
            "source.props" = {
              "node.name" = "nox-echo-cancel-source";
              "node.description" = "Microphone (echo cancelled)";
              "priority.session" = 3000;
            };
          };
        }
      ];
    };

    systemd.user.services = {
      nox-pulse-vm = service "vm" "pulse server for the VMs (playback only)" "block-record-stream" // {
        wantedBy = [ "default.target" ];
      };
      nox-pulse-mic =
        service "mic" "pulse server for the VMs' microphone (recording only, nox mic)"
          "block-playback-stream";
    };
  };
}
