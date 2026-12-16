# update-state: after a switch or update: autostart domains came up, running VMs boot the current runner, nox doctor has no FAIL
# An autostart domain that is active, or was stopped cleanly afterwards (by
# hand: Result=success, and it was active once), is fine; a failed start, a
# unit that never started or is unknown is not
autostart_ok() {
  local bad=0 u state load entered
  for u in $(jq -r '.autostart[]' "$config"); do
    load=$(systemctl show -p LoadState --value "$u")
    entered=$(systemctl show -p ActiveEnterTimestamp --value "$u")
    state=$(systemctl show -p ActiveState --value "$u")/$(systemctl show -p Result --value "$u")
    [ "$load" = loaded ] || state="$state (LoadState=$load)"
    [ -n "$entered" ] || [ "${state%%/*}" = active ] || state="$state (never active)"
    case "$state" in
      active/* | inactive/success) echo "$u: $state" ;;
      *)
        echo "FAILED $u: $state"
        bad=1
        ;;
    esac
  done
  return $bad
}

# /var/lib/microvms/<vm>/current (the runner of this system) against booted
# (the runner the VM started with): differs after a switch until a restart
runners_current() {
  local bad=0 d vm
  for d in /var/lib/microvms/*/; do
    vm=$(basename "$d")
    vm_active "$vm" || continue
    if [ "$(readlink -f "$d/current")" = "$(readlink -f "$d/booted")" ]; then
      echo "current $vm"
    else
      echo "STALE: $vm (nox restart $vm)"
      bad=1
    fi
  done
  return $bad
}

doctor_clean() {
  local out
  out=$(nox doctor --json) || true
  printf '%s' "$out" | jq -r '.data.checks[]? | select(.stat == "fail") | "FAIL \(.check): \(.detail)"'
  [ "$(printf '%s' "$out" | jq -r '.data.fail // "none"')" = 0 ]
}

step "autostart domains up (or stopped cleanly)" autostart_ok
step "running VMs on the current runner" runners_current
step "nox doctor without FAIL" doctor_clean
