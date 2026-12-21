# bash completion for nox. VM names come from /etc/nox/registry.json (`vms`,
# a JSON list of names, written by the NixOS module programs.nox).

_nox_vms() {
  local f=/etc/nox/registry.json
  [ -r "$f" ] && grep -o '"vms":\[[^]]*\]' "$f" | sed 's/^"vms"://' | tr -d '[]"' | tr ',' ' '
}

_nox() {
  # `nox --json <cmd> …`: complete as without it
  if [ "${COMP_WORDS[1]-}" = --json ] && [ "$COMP_CWORD" -gt 1 ]; then
    COMP_WORDS=("${COMP_WORDS[0]}" "${COMP_WORDS[@]:2}")
    COMP_CWORD=$((COMP_CWORD - 1))
  fi
  local cur=${COMP_WORDS[COMP_CWORD]} cmd=${COMP_WORDS[1]-} words="" i n=0
  if [ "$COMP_CWORD" -eq 1 ]; then
    words="list ls start stop restart disp backup pull run exec ssh clip copy printers update rebuild mic dns usb input lab doctor fetch test rollback gc xen nix root help --json --help --version"
    mapfile -t COMPREPLY < <(compgen -W "$words" -- "$cur")
    return
  fi
  # positional words between the command and the cursor
  for ((i = 2; i < COMP_CWORD; i++)); do
    [[ ${COMP_WORDS[i]} == -* ]] || n=$((n + 1))
  done
  case "$cmd" in
    list | ls) words="--running --stale --group" ;;
    start | restart) words="$(_nox_vms) --running --stale --group --fresh" ;;
    stop) words="$(_nox_vms) --running --stale --group" ;;
    run | exec | ssh)
      if [ "$n" -eq 0 ]; then
        words="$(_nox_vms)"
      elif [ "$n" -eq 1 ] && [ "$cmd" != ssh ]; then
        mapfile -t COMPREPLY < <(compgen -c -- "$cur")
        return
      else
        compopt -o default
        COMPREPLY=()
        return
      fi
      ;;
    clip) [ "$n" -eq 0 ] && words="copy paste" ;;
    printers) [ "$n" -eq 0 ] && words="--menu" ;;
    copy)
      if [[ $cur == -* ]]; then
        words="-m --move -n --dry-run --max"
      elif [ "$n" -eq 0 ]; then
        words="$(_nox_vms)"
      elif [ "$n" -eq 1 ]; then
        # the target VM (after a source VM) or already a file
        compopt -o default
        mapfile -t COMPREPLY < <(compgen -W "$(_nox_vms)" -- "$cur")
        return
      else
        compopt -o default
        COMPREPLY=()
        return
      fi
      ;;
    backup)
      # [--level N] <vm>[:disk,…] | dom0 | builder | --all
      if [ "$n" -eq 0 ]; then
        words="$(_nox_vms) dom0 builder --all --level restore disks list prune close help"
      else
        case "${COMP_WORDS[2]}" in
          restore) words="$(_nox_vms) dom0 builder --all --from" ;;
          disks) words="$(_nox_vms) --all" ;;
          prune) words="$(_nox_vms) dom0 builder --keep -n" ;;
          list | close | help) words="" ;;
          *) words="$(_nox_vms) dom0 builder --all --level" ;;
        esac
      fi
      ;;
    pull) if [ "$n" -eq 0 ]; then words="$(_nox_vms)"; else words="-y --yes"; fi ;;
    update) words="--all -y --yes --switch --machine --branch --parallel --max-jobs --cores --builder" ;;
    rebuild) words="--all -y --yes --switch --iso --machine --branch --parallel --max-jobs --cores --builder" ;;
    mic) [ "$n" -eq 0 ] && words="on off status" ;;
    dns) [ "$n" -eq 0 ] && words="native default" ;;
    fetch) words="--share" ;;
    test) words="--record --needles --list" ;;
    rollback)
      if [ "$n" -eq 0 ]; then words="$(_nox_vms)"
      elif [ "${COMP_WORDS[COMP_CWORD - 1]}" = --gen ]; then words="mark"
      else words="--gen --mark --unmark --reset -y --yes"; fi
      ;;
    gc) words="--keep --dry-run -n -y --yes" ;;
    usb)
      if [ "$n" -eq 0 ]; then
        words="list ls attach detach allow-input"
      elif [ "${COMP_WORDS[2]}" = attach ] && [ "$n" -eq 2 ]; then
        words="$(_nox_vms)"
      elif [ "${COMP_WORDS[2]}" = attach ]; then
        words="-y --yes"
      fi
      ;;
    lab)
      if [ "$n" -eq 0 ]; then
        words="list ls status attach detach"
      elif [ "$n" -eq 1 ] && [ "${COMP_WORDS[2]}" != list ]; then
        words="$(_nox_vms)"
      fi
      ;;
    doctor) words="-v -vv --ack --mark" ;;
    disp)
      if [ "${COMP_WORDS[COMP_CWORD - 1]}" = --from ]; then
        words="$(_nox_vms)"
      elif [ "$n" -eq 0 ]; then
        words="--from"
      fi
      ;;
    input)
      if [ "$n" -eq 0 ]; then
        words="to back"
      elif [ "$n" -eq 1 ]; then
        words="$(_nox_vms)"
        [ "${COMP_WORDS[2]}" = to ] && words="$words --bt -y --yes"
      fi
      ;;
  esac
  mapfile -t COMPREPLY < <(compgen -W "$words" -- "$cur")
}

complete -F _nox nox
