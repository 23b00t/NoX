# gui-window: nox run <vm> foot shows a window (label prefix in its app id) in time, its content matches the needle
need_vms 1
vm=$VM_A
win=""
cleanup() {
  [ -z "$win" ] || close_window "$win"
  clip_restore
}

# Fixed content, no prompt or clock: the same pixels on every run
open_window() {
  before=$(window_ids)
  nox run "$vm" foot --app-id nox-test -T nox-test sh -c \
    'printf "\033[2J\033[HNoX E2E window test\n0123456789 abcdefghijklmnopqrstuvwxyz\n"; sleep 300'
}
find_window() {
  win=$(wait_window "^\\[$vm\\] nox-test\$" 30 "$before") && echo "window $win"
}

clip_save
step "start $vm" vm_up "$vm"
step "nox run $vm foot" open_window
step "window [$vm] nox-test appears" find_window
# foot draws after mapping; a moment before the shot
sleep 1
step "screenshot" shot "$win" gui-window
step "matches the needle" expect_needle gui-window
