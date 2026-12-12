# webcam: the configured camera to its VM over sys-usb (nox usb attach), /dev/video0 there, back (detach); the VM's and the camera's state restored
dev=$(jq -r '.webcam.device // ""' "$config")
vm=$(jq -r '.webcam.vm // ""' "$config")
[ -n "$dev" ] || skip "no webcam configured (nox.dev.e2e.webcam)"
was_running=0
vm_active "$vm" && was_running=1
owner_before=""
cleanup() {
  local now
  now=$(owner)
  if [ -n "$owner_before" ] && [ "$now" != "$owner_before" ]; then
    if [ "$owner_before" = sys-usb ]; then nox usb detach "$dev"; else nox usb attach "$dev" "$owner_before"; fi
  fi
  [ "$was_running" = 1 ] || nox stop "$vm"
}

owner() { nox --json usb list | jq -r --arg d "$dev" '.data.devices[] | select(.name == $d) | .owner'; }
attach() {
  local t0
  owner_before=$(owner)
  echo "before: $owner_before"
  if [ "$owner_before" = "$vm" ]; then nox usb detach "$dev" || return 1; fi
  t0=$(now_ms)
  nox usb attach "$dev" "$vm" && wait_for 20 sh -c "[ \"\$(nox --json usb list | jq -r --arg d '$dev' '.data.devices[] | select(.name == \$d) | .owner')\" = '$vm' ]" &&
    echo "attached in $(($(now_ms) - t0)) ms"
}
video_dev() {
  vm_sh "$vm" "for i in \$(seq 1 40); do [ -e /dev/video0 ] && break; sleep 0.5; done; ls /dev/video*; cat /sys/class/video4linux/video0/name"
}
detach() {
  nox usb detach "$dev" &&
    vm_sh "$vm" "for i in \$(seq 1 20); do [ -e /dev/video0 ] || break; sleep 0.5; done; ! [ -e /dev/video0 ]"
}

step "start $vm" vm_up "$vm"
step "nox usb attach $dev $vm" attach
step "/dev/video0 in $vm" video_dev
step "nox usb detach $dev: gone in $vm" detach
