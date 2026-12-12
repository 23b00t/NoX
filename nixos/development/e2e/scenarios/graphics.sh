# graphics: a full-size foot window in the first test VM scrolling text as fast as it can; time to the window and frames per second in dom0
need_vms 1
vm=$VM_A
win=""
cleanup() { [ -z "$win" ] || close_window "$win"; }

open_window() {
  local before t0
  before=$(window_ids)
  t0=$(now_ms)
  nox run "$vm" foot --app-id nox-test -T nox-test sh -c 'while :; do seq 1 100000; done' &&
    win=$(wait_window "^\\[$vm\\] nox-test\$" 30 "$before") || return 1
  echo "window $win after $(($(now_ms) - t0)) ms"
  [ $(($(now_ms) - t0)) -le 5000 ]
}
measure() {
  sleep 1
  cast_fps window "$win" 6 || return 1
  echo "average $fps fps"
  awk -v f="$fps" 'BEGIN { exit !(f >= 20) }'
}

step "start $vm" vm_up "$vm"
step "nox run: window within 5 s" open_window
step "at least 20 fps in dom0" measure
