# copy: vm-copy of a file from the first test VM to the second (dom0's policy allows this pair, nox.dev.e2e); arrives in ~/Incoming/<source>
need_vms 2
a=$VM_A
b=$VM_B
name="nox-test-copy-$(date +%s%N).txt"
content="nox-test copy $name"

make_file() { vm_sh "$a" "mkdir -p ~/nox-test && printf %s '$content' >~/nox-test/$name && sha256sum ~/nox-test/$name"; }

# Run in A like a person would; the pair's allow rule means no question
copy_file() { vm_sh "$a" "vm-copy '$b' ~/nox-test/$name"; }
arrived() {
  local got
  got=$(vm_sh "$b" "for i in \$(seq 30); do [ -f ~/Incoming/$a/$name ] && break; sleep 1; done; cat ~/Incoming/$a/$name") || return 1
  echo "in $b: $got"
  [ "$got" = "$content" ]
}
cleanup() {
  vm_sh "$a" "rm -f ~/nox-test/$name" >/dev/null
  vm_sh "$b" "rm -f ~/Incoming/$a/$name" >/dev/null
}

both_up() { vm_up "$a" && vm_up "$b"; }
step "start $a and $b" both_up
step "test file in $a" make_file
step "vm-copy $a -> $b" copy_file
step "file in $b ~/Incoming/$a" arrived
