# nox-test: end-to-end checks of the running system (nox.dev.e2e).
# Scenarios: scenarios/<name>.sh in the order of scenarios/order, built
# from `step` and the helpers below; a failing step ends its scenario,
# `cleanup` runs in any case. Run directory: ~/.local/state/nox-test/<time>/.
# @scenarios@ and @config@ (JSON: vms, needles, autostart) come from e2e.nix.

# The steps check exit codes themselves (writeShellApplication sets errexit)
set +o errexit

scenarios=@scenarios@
config=@config@

usage() {
  cat <<EOF
Usage: nox test [--record] [--needles DIR] [--json] [scenario...]
       nox test --list

End-to-end checks of the running system (nox.dev.e2e). Without scenarios:
all of them, in the order of --list. Exit 0: all passed (or skipped), 1: a
failure, 2: usage.

  --record        take new needles instead of comparing (into --needles DIR,
                  else into the run directory; copy them into the config repo)
  --needles DIR   needles from DIR instead of the configured ones
  --json          one JSON object on stdout (scenarios, steps, durations)
  --list          the scenarios with their description
EOF
}

record=0
json=0
list=0
needles=$(jq -r '.needles // ""' "$config")
selected=()
while [ $# -gt 0 ]; do
  case "$1" in
    --record) record=1 ;;
    --json) json=1 ;;
    --needles)
      [ $# -ge 2 ] || {
        usage >&2
        exit 2
      }
      needles=$(realpath -m "$2")
      shift
      ;;
    --list) list=1 ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      usage >&2
      exit 2
      ;;
    *) selected+=("$1") ;;
  esac
  shift
done

if [ "$list" = 1 ]; then
  while read -r s; do
    printf '%s\t%s\n' "$s" "$(sed -n '1s/^# [^:]*: //p' "$scenarios/$s.sh")"
  done <"$scenarios/order" | if [ "$json" = 1 ]; then
    jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {name: .[0], description: .[1]})'
  else
    awk -F'\t' '{ printf "%-14s %s\n", $1, $2 }'
  fi
  exit 0
fi

if [ ${#selected[@]} -eq 0 ]; then
  mapfile -t selected <"$scenarios/order"
fi
for s in "${selected[@]}"; do
  [ -f "$scenarios/$s.sh" ] || {
    echo "nox test: no scenario $s (nox test --list)" >&2
    exit 2
  }
done

# No input from the terminal: timeout(1) puts its command in its own process
# group, where a read from the terminal stops it (SIGTTIN; nox-rpc reads stdin)
exec </dev/null

run_dir="${XDG_STATE_HOME:-$HOME/.local/state}/nox-test/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$run_dir"
results="$run_dir/results.tsv"
: >"$results"
if [ "$record" = 1 ] && [ -z "$needles" ]; then
  needles="$run_dir/needles"
fi
VM_A=$(jq -r '.vms[0] // ""' "$config")
VM_B=$(jq -r '.vms[1] // ""' "$config")
export VM_A VM_B

# fd 3: the terminal's stderr, also from inside a step (whose output goes
# to its log)
exec 3>&2
say() { [ "$json" = 1 ] || printf '%s\n' "$*" >&3; }
now_ms() { date +%s%3N; }

# --- helpers for the scenarios ----------------------------------------

# step <name> <command...>: run it, log its output, record pass/fail and the
# duration; a failure ends the scenario (exit 1 of its subshell)
step() {
  # _s_*: bash locals are visible in the called command, so no common names
  local _s_name=$1 _s_t0 _s_rc _s_log
  shift
  _s_log="$run_dir/$scenario.$((++step_no)).log"
  _s_t0=$(now_ms)
  "$@" >"$_s_log" 2>&1
  _s_rc=$?
  local _s_ms=$(($(now_ms) - _s_t0)) _s_stat=pass
  [ $_s_rc -eq 0 ] || _s_stat=fail
  printf '%s\t%s\t%s\t%s\t%s\n' "$scenario" "$_s_name" "$_s_stat" "$_s_ms" \
    "$(tail -n 3 "$_s_log" | tr '\t\n' '  ' | cut -c1-300)" >>"$results"
  say "  $(printf '%-4s' "$_s_stat") $(printf '%6d' "$_s_ms") ms  $_s_name"
  if [ $_s_rc -ne 0 ]; then
    [ "$json" = 1 ] || sed 's/^/        | /' "$_s_log" | tail -n 5 >&2
    exit 1
  fi
}

# skip <reason>: the scenario cannot run here (no test VMs configured, …)
skip() {
  printf '%s\t%s\t%s\t%s\t%s\n' "$scenario" "-" skip 0 "$1" >>"$results"
  say "  skip          $1"
  exit 0
}

need_vms() {
  local n=$1
  [ -n "$VM_A" ] || skip "no test VMs (nox.dev.e2e.vms)"
  [ "$n" -lt 2 ] || [ -n "$VM_B" ] || skip "needs two test VMs (nox.dev.e2e.vms)"
}

# wait_for <seconds> <command...>: until the command succeeds
wait_for() {
  local secs=$1 end
  shift
  end=$(($(date +%s) + secs))
  until "$@"; do
    [ "$(date +%s)" -lt "$end" ] || {
      echo "timeout after ${secs}s: $*"
      return 1
    }
    sleep 0.5
  done
}

rpc_ping() { [ "$(timeout 5 nox-rpc --dom0 ping "$1" 2>/dev/null)" = ok ]; }
vm_active() { systemctl is-active --quiet "microvm@$1.service"; }
# xl_names: the Xen domains' names; fails (instead of an empty list) when
# xl cannot be asked, e.g. no sudo rule
xl_names() {
  local out
  out=$(timeout 10 sudo -n xl list 2>&1) || {
    echo "sudo -n xl list failed: $out" >&2
    return 1
  }
  printf '%s\n' "$out" | awk 'NR > 1 { print $1 }'
}
# xen_gone <vm>: no Xen domain <vm>-vm; false when xl cannot be asked
xen_gone() {
  local names
  names=$(xl_names) || return 1
  ! grep -qx "$1-vm" <<<"$names"
}

# vm_up <vm>: started (if not running) and answering rpc
vm_up() {
  vm_active "$1" || nox start "$1" || return 1
  wait_for 120 rpc_ping "$1"
}

# vm_down <vm>: stopped, unit inactive and the Xen domain gone
vm_down() {
  if vm_active "$1"; then nox stop "$1" || return 1; fi
  xl_names >/dev/null || return 1
  wait_for 60 sh -c "! systemctl is-active --quiet microvm@$1.service" &&
    wait_for 30 xen_gone "$1"
}

windows() { niri msg -j windows; }

# wait_window <app id regex> <seconds> [ids to ignore]: print the id of a
# window whose app id matches and that is not in the ignore list
wait_window() {
  local re=$1 secs=$2 ignore=${3:-} end id
  end=$(($(date +%s) + secs))
  while :; do
    id=$(windows | jq -r --arg re "$re" --arg ign " $ignore " \
      '[.[] | select((.app_id // "") | test($re)) | (" \(.id) ") as $i | select($ign | contains($i) | not)] | last | .id // empty')
    if [ -n "$id" ]; then
      echo "$id"
      return 0
    fi
    [ "$(date +%s)" -lt "$end" ] || {
      echo "no window matching $re after ${secs}s" >&2
      return 1
    }
    sleep 0.3
  done
}

window_ids() { windows | jq -r '[.[].id] | join(" ")'; }
close_window() { niri msg action close-window --id "$1"; }
focus_window() { niri msg action focus-window --id "$1"; }

# shot <window id> <name>: the window's content (no border, no bar) into
# the run directory. niri also puts it into the clipboard: clip_save first
shot() {
  niri msg action screenshot-window --id "$1" --write-to-disk true --path "$run_dir/$2.png" >/dev/null &&
    wait_for 5 test -s "$run_dir/$2.png"
}

# expect_needle <name> [fuzz %] [max differing pixels in ‰]: compare the shot
# with the needle; --record stores the shot as the new needle instead
expect_needle() {
  local name=$1 fuzz=${2:-8} permille=${3:-2} shot="$run_dir/$1.png" needle size total diff
  if [ "$record" = 1 ]; then
    mkdir -p "$needles" && cp "$shot" "$needles/$name.png" && echo "recorded $needles/$name.png"
    return
  fi
  needle="$needles/$name.png"
  [ -f "$needle" ] || {
    echo "no needle $needle (nox test --record)"
    return 1
  }
  size=$(magick identify -format '%wx%h' "$shot")
  [ "$size" = "$(magick identify -format '%wx%h' "$needle")" ] || {
    echo "size $size differs from the needle's $(magick identify -format '%wx%h' "$needle")"
    return 1
  }
  total=$((${size%x*} * ${size#*x}))
  # AE comes as %g: 2.0736e+06 from 1 Mpixel on; awk reads that
  diff=$(magick compare -metric AE -fuzz "$fuzz%" "$shot" "$needle" "$run_dir/$name.diff.png" 2>&1 >/dev/null |
    awk 'NR == 1 && $1 ~ /^[0-9.e+]+$/ { printf "%d", $1 }')
  [ -n "$diff" ] || {
    echo "magick compare gave no pixel count"
    return 1
  }
  echo "$diff of $total pixels differ (fuzz $fuzz %, allowed $((total * permille / 1000)))"
  [ "$diff" -le $((total * permille / 1000)) ]
}

# vm_sh <vm> <script>: run a shell script in the VM and print its output.
# No return channel but the outbox: `nox exec` runs it in a terminal window
# of the VM, which writes ~/outbox/<file>; `nox pull -y` fetches it, the
# window is closed. The script's exit code is the last line
vm_sh() {
  local vm=$1 script=$2 f before id out rc
  f="nox-test-$(date +%s%N)"
  before=$(window_ids)
  nox exec "$vm" sh -c "mkdir -p ~/outbox; { $script ; } >~/outbox/$f.tmp 2>&1; echo \"rc=\$?\" >>~/outbox/$f.tmp; mv ~/outbox/$f.tmp ~/outbox/$f" >/dev/null || return 1
  wait_for 60 sh -c "nox pull -y '$vm' '$f' >/dev/null 2>&1" || return 1
  out=$(cat "$HOME/Incoming/$vm/$f")
  rm -f "$HOME/Incoming/$vm/$f"
  id=$(wait_window "^\\[$vm\\] " 5 "$before") && close_window "$id"
  rc=${out##*rc=}
  printf '%s\n' "${out%rc=*}"
  return "$rc"
}

# dom0's clipboard: saved before a scenario touches it, written back after
clip_save() {
  clip_type=$(wl-paste -l 2>/dev/null | head -n 1)
  if [ -n "$clip_type" ]; then
    wl-paste -n -t "$clip_type" >"$run_dir/.clip" 2>/dev/null
  fi
}
clip_restore() {
  if [ -n "${clip_type:-}" ]; then
    # wl-copy stays as the selection's owner: none of our descriptors
    wl-copy -t "$clip_type" <"$run_dir/.clip" >/dev/null 2>&1 3>&-
  else
    wl-copy --clear >/dev/null 2>&1 3>&-
  fi
  rm -f "$run_dir/.clip"
}

# --- audio --------------------------------------------------------------

# awk program: s16le mono 48 kHz on stdout (-v f=<Hz> -v secs=<s>), run
# with LC_ALL=C; also sent into the VMs, so no single quotes in it
# shellcheck disable=SC2034 # used by the scenarios
TONE_AWK='BEGIN { r = 48000; n = int(secs * r); for (i = 0; i < n; i++) { v = int(8000 * sin(6.2831853 * f * i / r)); if (v < 0) v += 65536; printf "%c%c", v % 256, int(v / 256) } }'

# awk program: a sweep 300-3000 Hz every 0.5 s (-v secs=<s>); the echo
# canceller's noise suppression keeps it, a steady tone it damps
# shellcheck disable=SC2034 # used by the scenarios
CHIRP_AWK='BEGIN { r = 48000; n = int(secs * r); for (i = 0; i < n; i++) { t = (i % 24000) / 24000; ph += 6.2831853 * (300 + 2700 * t) / r; v = int(8000 * sin(ph)); if (v < 0) v += 65536; printf "%c%c", v % 256, int(v / 256) } }'

# analyze_raw <file>: s16le mono 48 kHz in 20 ms windows: onset of the
# first window above the level, mean RMS and frequency (zero crossings)
# while active, silent windows between the first and the last active one
analyze_raw() {
  od -An -v -td2 -w2 "$1" | awk '
    { s = $1; sum += s * s; if (n > 0 && (s >= 0) != (prev >= 0)) zc++; prev = s; n++
      if (n == 960) {
        w++; rms = sqrt(sum / n); lvl[w] = rms
        if (rms > 1000) { if (!on) on = w; last = w; act++; arms += rms; azc += zc }
        sum = 0; n = 0; zc = 0
      } }
    END {
      if (!on) { print "onset_ms=- level=0 freq=0 gaps=0 active_ms=0"; exit }
      for (i = on; i <= last; i++) if (lvl[i] < 300) gaps++
      printf "onset_ms=%d level=%d freq=%d gaps=%d active_ms=%d\n",
        (on - 1) * 20, arms / act, azc / act * 25, gaps, act * 20 }'
}

# field <key> <analyze_raw line>
field() { printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p"; }

pw_node_id() {
  pw-dump | jq -r --arg n "$1" '[.[] | select(.type == "PipeWire:Interface:Node")
    | select(.info.props["node.name"] == $n) | .id] | first // empty'
}
# pw_null <name> <media class>: a null node (Audio/Sink or Audio/Source/Virtual)
pw_null() {
  pw-cli create-node adapter "{ factory.name=support.null-audio-sink node.name=$1 node.description=$1 media.class=$2 audio.position=[ MONO ] audio.rate=48000 object.linger=true }" >/dev/null &&
    wait_for 5 test -n "$(pw_node_id "$1")"
}
pw_destroy() {
  local id
  id=$(pw_node_id "$1")
  [ -z "$id" ] || pw-cli destroy "$id"
}
# Default sink/source (metadata key default.configured.audio.*): saved,
# set, written back
default_get() { pw-metadata 0 "$1" 2>/dev/null | sed -n "s/.*value:'\(.*\)' type:.*/\1/p"; }
default_set() { pw-metadata 0 "$1" "{\"name\":\"$2\"}" Spa:String:JSON >/dev/null; }
default_restore() {
  if [ -n "$2" ]; then
    pw-metadata 0 "$1" "$2" Spa:String:JSON >/dev/null
  else
    pw-metadata -d 0 "$1" >/dev/null
  fi
}

# --- video ----------------------------------------------------------------

# cast_fps <window|output> <id> <seconds>: frames per second that reach dom0
# from a niri cast of a window or output (gst fpsdisplaysink). Linked by hand:
# wireplumber does not link a pipewiresrc to niri's cast stream by target
cast_fps() {
  local node src dst gst_pid out
  coproc CAST { exec nox-wm cast "$1" "$2"; }
  read -r -t 10 node <&"${CAST[0]}" || {
    echo "no cast node"
    return 1
  }
  LC_ALL=C timeout $(($3 + 3)) gst-launch-1.0 -v pipewiresrc autoconnect=false client-name=nox-test-fps \
    ! fpsdisplaysink video-sink=fakesink text-overlay=false sync=false >"$run_dir/fps.out" 2>&1 &
  gst_pid=$!
  wait_for 5 sh -c "pw-link -i | grep -q '^nox-test-fps:'" || return 1
  src=$(pw-dump | jq -r --argjson n "$node" '[.[] | select(.type == "PipeWire:Interface:Port")
    | select(.info.direction == "output" and .info.props["node.id"] == $n) | .id] | first // empty')
  dst=$(pw-link -i -I | awk '/nox-test-fps:input/ { print $1; exit }')
  pw-link "$src" "$dst" || return 1
  sleep "$3"
  out=$(grep -o 'last-message = rendered.*' "$run_dir/fps.out" | tail -n 1)
  kill "$gst_pid" 2>/dev/null
  # stdin closed: nox-mutter-cast stops the cast (a kill leaves niri's node)
  local wfd=${CAST[1]}
  exec {wfd}>&-
  wait "$gst_pid" 2>/dev/null
  echo "${out#last-message = }"
  fps=$(printf '%s' "$out" | sed -n 's/.*average: \([0-9.]*\).*/\1/p')
  [ -n "$fps" ]
}

# --- run --------------------------------------------------------------

t_start=$(now_ms)
say "nox test: ${selected[*]} (run directory $run_dir)"
for scenario in "${selected[@]}"; do
  say "$scenario:"
  t0=$(now_ms)
  (
    step_no=0
    trap 'if declare -F cleanup >/dev/null; then cleanup >>"$run_dir/$scenario.cleanup.log" 2>&1; fi' EXIT
    # shellcheck source=/dev/null
    . "$scenarios/$scenario.sh"
  )
  rc=$?
  # A scenario that aborted (nounset, syntax error, …) has no fail row of
  # its own, one without any step row ran nothing: both are failures
  rows=$(awk -F'\t' -v s="$scenario" '$1 == s && $3 != "total" { n++; if ($3 == "fail") f = 1 }
    END { print (f ? "fail" : n + 0) }' "$results")
  if [ "$rows" != fail ] && { [ "$rc" -ne 0 ] || [ "$rows" = 0 ]; }; then
    why="scenario aborted (rc=$rc, logs $run_dir/$scenario.*)"
    [ "$rc" -ne 0 ] || why="scenario ran no step"
    printf '%s\t%s\t%s\t%s\t%s\n' "$scenario" "-" fail 0 "$why" >>"$results"
    say "  fail          $why"
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$scenario" "=" total "$(($(now_ms) - t0))" "" >>"$results"
done
total_ms=$(($(now_ms) - t_start))

summary=$(jq -R -s --arg dir "$run_dir" --argjson ms "$total_ms" '
  split("\n") | map(select(length > 0) | split("\t")
    | {scenario: .[0], step: .[1], stat: .[2], ms: (.[3] | tonumber), detail: .[4]})
  | group_by(.scenario) as $g
  | {
      ok: (map(select(.stat == "fail")) | length == 0),
      ms: $ms,
      runDir: $dir,
      scenarios: [$g[] | {
        name: .[0].scenario,
        stat: (if any(.stat == "fail") then "fail"
               elif any(.stat == "skip") then "skip" else "pass" end),
        ms: (map(select(.stat == "total")) | .[0].ms // 0),
        steps: [.[] | select(.stat != "total") | {name: .step, stat, ms, detail}]
      }]
    }' "$results")
if [ "$json" = 1 ]; then
  printf '%s\n' "$summary"
else
  printf '%s\n' "$summary" | jq -r '
    "\nresult: \(if .ok then "PASS" else "FAIL" end) in \(.ms / 1000 | floor) s: "
    + ([.scenarios[] | "\(.name) \(.stat) (\(.ms / 1000 * 10 | floor / 10) s)"] | join(", "))' >&2
fi
[ "$(printf '%s' "$summary" | jq -r .ok)" = true ]
