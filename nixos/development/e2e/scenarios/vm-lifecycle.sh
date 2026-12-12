# vm-lifecycle: start the first test VM, rpc ping, stop it, nothing left behind
need_vms 1
vm=$VM_A

step "$vm stopped before the test" vm_down "$vm"
step "start $vm (rpc answers)" vm_up "$vm"
step "rpc ping $vm" rpc_ping "$vm"
step "stop $vm" vm_down "$vm"
step "no Xen domain left" sh -c "! timeout 10 sudo -n xl list | awk '{ print \$1 }' | grep -qx '$vm-vm'"
