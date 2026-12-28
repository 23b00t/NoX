{
  lib,
  rustPlatform,
  pkg-config,
  llvmPackages_21,
  pipewire,
  gst_all_1,
}:
import ./crate.nix { inherit lib rustPlatform; } {
  pname = "nox-screencast";

  # nox-screencast-receive: PipeWire stream (bindgen) + GStreamer decoding
  nativeBuildInputs = [
    pkg-config
    # bindgen 0.69 (pipewire 0.8) emits empty structs with libclang >= 22
    (rustPlatform.bindgenHook.override { inherit (llvmPackages_21) clang; })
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
