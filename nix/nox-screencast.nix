{
  lib,
  rustPlatform,
  pkg-config,
  pipewire,
  gst_all_1,
}:
import ./crate.nix { inherit lib rustPlatform; } {
  pname = "nox-screencast";

  # nox-screencast-receive: PipeWire stream (bindgen) + GStreamer decoding
  nativeBuildInputs = [
    pkg-config
    rustPlatform.bindgenHook
  ];
  buildInputs = [
    pipewire
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
  ];

  meta = {
    description = "Screen sharing from dom0 into VMs: cast helper (dom0), portal backend, receiver and session-bus bridge (VMs)";
    mainProgram = "nox-screencast-portal";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
