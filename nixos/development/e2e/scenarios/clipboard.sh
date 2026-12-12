# clipboard: text copied in the first test VM arrives in the second through dom0's store (nox clip copy, then nox clip paste)
need_vms 2
a=$VM_A
b=$VM_B
text="nox-test clipboard $(date +%s%N)"
# vm-clip's store in dom0 (data + source): saved before, written back after
store="$XDG_RUNTIME_DIR/vm-clip"
win_a=""
win_b=""
cleanup() {
  [ -z "$win_a" ] || close_window "$win_a"
  [ -z "$win_b" ] || close_window "$win_b"
  rm -f "$store/data" "$store/source"
  if [ -d "$run_dir/.vm-clip" ]; then cp -p "$run_dir/.vm-clip/"* "$store/" 2>/dev/null; fi
  rm -rf "$run_dir/.vm-clip"
}
store_save() {
  mkdir -p "$run_dir/.vm-clip"
  if [ -f "$store/data" ]; then cp -p "$store/data" "$store/source" "$run_dir/.vm-clip/"; fi
}

both_up() { vm_up "$a" && vm_up "$b"; }

# wl-copy keeps serving the text after its shell ends; the window stays
# for the focus that `nox clip copy` reads
copy_in_a() {
  before=$(window_ids)
  nox exec "$a" sh -c "printf %s '$text' | wl-copy" &&
    win_a=$(wait_window "^\\[$a\\] " 20 "$before") && echo "window $win_a"
}
# Mod+Alt+C: the focused window's clipboard into dom0's store
copy_to_store() {
  focus_window "$win_a" && sleep 0.5 && nox clip copy &&
    echo "store: $(cat "$store/data") (from $(cat "$store/source"))" &&
    [ "$(cat "$store/data")" = "$text" ]
}
# Mod+Alt+V: the store into the focused window's clipboard (B's window)
paste_to_b() {
  local before
  before=$(window_ids)
  nox run "$b" foot --app-id nox-test -T nox-test sh -c 'sleep 120' &&
    win_b=$(wait_window "^\\[$b\\] nox-test\$" 30 "$before") &&
    focus_window "$win_b" && sleep 0.5 && nox clip paste
}
check_b() {
  local got
  got=$(vm_sh "$b" "wl-paste -n") || return 1
  echo "in $b: $got"
  [ "$got" = "$text" ]
}

store_save
step "start $a and $b" both_up
step "copy in $a" copy_in_a
step "nox clip copy ($a -> dom0's store)" copy_to_store
step "nox clip paste (store -> $b)" paste_to_b
step "text arrived in $b" check_b
