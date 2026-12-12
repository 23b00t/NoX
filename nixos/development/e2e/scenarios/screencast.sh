# screencast: the first test VM asks dom0 for the screen over its screencast socket (dom0's pick preset by nox-test, no picker); H.264 frames per second in the VM
need_vms 1
vm=$VM_A
preset="$XDG_RUNTIME_DIR/nox-screencast/$vm.test"
win=""
cleanup() {
  rm -f "$preset" "$HOME/Incoming/$vm/nox-test-cast.bin"
  systemctl --user stop "nox-screencast-$vm@*" 2>/dev/null
  [ -z "$win" ] || close_window "$win"
}

can_share() { systemctl --user cat "nox-screencast-$vm.socket" >/dev/null 2>&1; }
# Something that changes on the screen while it is shared
moving_window() {
  local before
  before=$(window_ids)
  nox run "$vm" foot --app-id nox-test -T nox-test sh -c 'while :; do seq 1 100000; done' &&
    win=$(wait_window "^\\[$vm\\] nox-test\$" 30 "$before") && sleep 1
}
preset_output() {
  local out
  out=$(nox-wm focused-output) || return 1
  printf 'output\t%s\n' "$out" >"$preset" && echo "preset: output $out"
}
# 6 s of the stream into the outbox, then to dom0. The terminal of
# `nox exec` takes the focus: the moving window goes back to the front
# before the share starts, or the screen would stand still
share() {
  local before ex f=nox-test-cast.bin
  before=$(window_ids)
  nox exec "$vm" sh -c "rm -f ~/outbox/$f; sleep 2; { printf 'screencast nox-test 1\n'; sleep 6; } | timeout 8 nc -U /run/nox-screencast.sock >~/outbox/$f.tmp; mv ~/outbox/$f.tmp ~/outbox/$f" >/dev/null || return 1
  ex=$(wait_window "^\\[$vm\\] " 10 "$before") && focus_window "$win"
  wait_for 40 sh -c "nox pull -y '$vm' '$f' >/dev/null 2>&1"
  local rc=$?
  [ -z "$ex" ] || close_window "$ex"
  return $rc
}
# Slices (NAL types 1, 5) with first_mb_in_slice 0, i.e. pictures, after
# the "ok <type>" line
check() {
  local f="$run_dir/screencast.bin" first frames
  mv "$HOME/Incoming/$vm/nox-test-cast.bin" "$f" || return 1
  first=$(head -n 1 "$f")
  echo "answer: $first, $(stat -c %s "$f") bytes"
  case "$first" in ok\ *) ;; *) return 1 ;; esac
  frames=$(tail -c +$((${#first} + 2)) "$f" | od -An -v -tu1 -w1 | awk '
    { b[NR % 4] = $1 }
    NR > 4 && b[(NR - 1) % 4] == 1 && b[(NR - 2) % 4] == 0 && b[(NR - 3) % 4] == 0 { t = $1 % 32; nal[t]++; want = (t == 1 || t == 5); next }
    want { if ($1 >= 128) n++; want = 0 }
    END { for (t in nal) printf "nal %d: %d\n", t, nal[t] > "/dev/stderr"; print n + 0 }' 2>"$run_dir/screencast.nal")
  cat "$run_dir/screencast.nal"
  echo "$frames pictures in 6 s: $((frames / 6)) fps"
  [ "$frames" -ge 90 ]
}

can_share || skip "$vm has no screen sharing (registry screenShare)"
step "start $vm" vm_up "$vm"
step "moving window" moving_window
step "dom0's pick preset (output)" preset_output
step "share the screen into $vm (6 s)" share
step "at least 15 fps of pictures" check
