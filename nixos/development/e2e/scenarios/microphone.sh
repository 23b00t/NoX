# microphone: a sweep on a test source in dom0 reaches the second test VM over nox mic and the echo canceller (level, frequency range)
need_vms 2
vm=$VM_B
mic_was=$(nox mic status 2>/dev/null)
player=""
cap=""
cleanup() {
  [ -z "$player" ] || kill "$player"
  [ -z "$cap" ] || pw-metadata -d "$cap" target.object >/dev/null
  [ "$mic_was" = on ] || nox mic off
  pw_destroy nox-test-mic
  rm -f "$HOME/Incoming/$vm/nox-test-mic.raw"
}

# A virtual source fed by a player linked by hand (a playback stream is
# never linked to a source); the echo canceller's capture records from it
test_source() {
  pw_null nox-test-mic Audio/Source/Virtual || return 1
  LC_ALL=C awk -v secs=30 "$CHIRP_AWK" |
    pw-cat --playback -P node.autoconnect=false -P node.name=nox-test-tone \
      --raw --format s16 --rate 48000 --channels 1 - &
  player=$!
  wait_for 5 sh -c "pw-link -o | grep -q '^nox-test-tone:'" &&
    pw-link nox-test-tone:output_MONO nox-test-mic:input_MONO || return 1
  cap=$(pw_node_id nox-echo-cancel-capture)
  [ -n "$cap" ] && pw-metadata "$cap" target.object nox-test-mic >/dev/null
}
record_in_vm() {
  vm_sh "$vm" "rm -f ~/outbox/nox-test-mic.raw; for i in \$(seq 1 30); do pw-cli ls Node | grep -q nox-dom0-mic && break; sleep 0.5; done; timeout 4 pw-record --target nox-dom0-mic --rate 48000 --channels 1 --format s16 --raw ~/outbox/nox-test-mic.raw; ls -l ~/outbox/nox-test-mic.raw" &&
    nox pull -y "$vm" nox-test-mic.raw
}
check() {
  local r
  r=$(analyze_raw "$HOME/Incoming/$vm/nox-test-mic.raw")
  echo "$r"
  [ "$(field freq "$r")" -ge 900 ] && [ "$(field freq "$r")" -le 2400 ] &&
    [ "$(field level "$r")" -ge 1000 ] && [ "$(field active_ms "$r")" -ge 2000 ]
}

step "start $vm" vm_up "$vm"
step "test source into the echo canceller" test_source
step "nox mic on" nox mic on
step "record 4 s in $vm (nox-dom0-mic)" record_in_vm
step "sweep in $vm: level, frequency" check
