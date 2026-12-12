# video: VLC in the second test VM plays a 30 fps clip; frames per second that reach dom0 (niri cast of the window)
need_vms 2
vm=$VM_B
win=""
cleanup() {
  [ -z "$win" ] || close_window "$win"
  vm_sh "$vm" "rm -f ~/nox-test/clip.y4m" >/dev/null
}

has_vlc() { vm_sh "$vm" "command -v vlc"; }
# 640x360, 60 frames, a white bar moving right: Y4M, which VLC plays as is
make_clip() {
  vm_sh "$vm" "mkdir -p ~/nox-test && cd ~/nox-test && printf 'YUV4MPEG2 W640 H360 F30:1 Ip A1:1 C420jpeg\n' >clip.y4m && i=0 && while [ \$i -lt 60 ]; do printf 'FRAME\n' >>clip.y4m; magick -size 640x360 xc:'#202030' -fill white -draw \"rectangle \$((i * 10)),0 \$((i * 10 + 40)),360\" -sampling-factor 4:2:0 -depth 8 yuv:- >>clip.y4m; i=\$((i + 1)); done; ls -l clip.y4m"
}
play() {
  local before
  before=$(window_ids)
  nox run "$vm" vlc --no-audio --loop --no-video-title-show --no-qt-privacy-ask /home/user/nox-test/clip.y4m &&
    win=$(wait_window "^\\[$vm\\] vlc\$" 30 "$before") && echo "window $win" && sleep 3
}
measure() {
  cast_fps window "$win" 6 || return 1
  echo "average $fps fps (clip: 30)"
  awk -v f="$fps" 'BEGIN { exit !(f >= 25) }'
}

step "start $vm" vm_up "$vm"
has_vlc >/dev/null 2>&1 || skip "no vlc in $vm"
step "30 fps test clip in $vm" make_clip
step "VLC plays it" play
step "at least 25 fps in dom0" measure
