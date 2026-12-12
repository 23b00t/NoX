# sound: a 440 Hz tone played in the first test VM reaches dom0 (level, frequency, no gaps, time to the first sound)
need_vms 1
vm=$VM_A
key=default.configured.audio.sink
saved=$(default_get "$key")
rec_pid=""
cleanup() {
  [ -z "$rec_pid" ] || kill "$rec_pid"
  default_restore "$key" "$saved"
  pw_destroy nox-test-sink
}

test_sink() { pw_null nox-test-sink Audio/Sink && default_set "$key" nox-test-sink; }
record() {
  pw-record --target nox-test-sink -P stream.capture.sink=true --rate 48000 --channels 1 \
    --format s16 --raw "$run_dir/sound.raw" &
  rec_pid=$!
  t_rec=$(now_ms)
  sleep 0.5
}
play() {
  t_play=$(now_ms)
  vm_sh "$vm" "LC_ALL=C awk -v f=440 -v secs=3 '$TONE_AWK' | pw-cat --playback --raw --format s16 --rate 48000 --channels 1 -"
}
check() {
  local r onset
  sleep 1
  kill -INT "$rec_pid" && wait "$rec_pid"
  rec_pid=""
  r=$(analyze_raw "$run_dir/sound.raw")
  echo "$r"
  onset=$(field onset_ms "$r")
  [ "$onset" != - ] || return 1
  echo "first sound $((t_rec + onset - t_play)) ms after the start in $vm (nox exec, shell, pipewire, tunnel)"
  [ "$(field freq "$r")" -ge 430 ] && [ "$(field freq "$r")" -le 450 ] &&
    [ "$(field level "$r")" -ge 2000 ] && [ "$(field gaps "$r")" -eq 0 ] &&
    [ "$(field active_ms "$r")" -ge 2800 ]
}

step "start $vm" vm_up "$vm"
step "test sink as dom0's default" test_sink
step "record the test sink" record
step "play 3 s 440 Hz in $vm" play
step "tone in dom0: 440 Hz, level, no gaps" check
