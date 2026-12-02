# dom0's hardware status for waybar (desktop/waybar.nix). In dom0 waybar reads
# it itself; with the GUI domain (nox.gui.domain = "sys-gui") dom0 runs these
# scripts and hands their output to sys-gui over xenstore
# (dom0/gui-domain.nix), whose waybar shows it (nox.desktop.waybar.hostStatus)
{ pkgs, theme }:
let
  # waybar's Nerd Font glyphs
  g = code: builtins.fromJSON ''"\u${code}"'';
  # (from PATH: dom0's PipeWire, or sys-audio's card via its wpctl)
  wpctl = "wpctl";
in
{
  # custom/cputemp
  cputemp = ''
    #!/usr/bin/env bash
    # CPU sensor from sysfs: coretemp (Intel, temp1 = package) or k10temp
    # (AMD); under a PV dom0 coretemp may be missing, then the ACPI zone
    temp_int=""
    for want in coretemp k10temp zenpower acpitz; do
      for h in /sys/class/hwmon/hwmon*; do
        if [[ "$(cat "$h/name" 2>/dev/null)" == "$want" && -r "$h/temp1_input" ]]; then
          temp_int=$(( $(cat "$h/temp1_input") / 1000 ))
          break 2
        fi
      done
    done
    if [[ -z "$temp_int" ]]; then
      echo "?"
      exit 0
    fi
    temp="$temp_int"
    if [[ $temp_int -ge 85 ]]; then
      color="${theme.color.urgent}"
    elif [[ $temp_int -ge 76 ]]; then
      color="${theme.color.warn}"
    else
      color="${theme.color.fg}"
    fi
    echo "<span color=\"$color\">$temp°C</span>"
  '';

  # custom/vm-mic: mic volume, plus whether the VMs may record (red)
  vmMic = pkgs.writeShellScript "waybar-vm-mic" ''
    vol=$(wpctl get-volume @DEFAULT_AUDIO_SOURCE@)
    case "$vol" in
      *MUTED*) vol="mute" ;;
      *) vol=$(echo "$vol" | awk '{ printf "%d%%", $2 * 100 + 0.5 }') ;;
    esac
    if systemctl --user is-active --quiet nox-pulse-mic.service; then
      echo "{\"text\": \" VM $vol\", \"class\": \"on\", \"tooltip\": \"VMs may record: click to stop (nox mic off), scroll: volume\"}"
    else
      echo "{\"text\": \" $vol\", \"tooltip\": \"VMs may not record (nox mic on), scroll: volume\"}"
    fi
  '';

  # The GUI domain's custom modules for what waybar's own modules read from
  # sysfs or PipeWire in dom0 (battery, backlight, pulseaudio): JSON lines
  battery = pkgs.writeShellScript "nox-status-battery" ''
    bat=""
    for c in /sys/class/power_supply/BAT*; do
      [ -r "$c/capacity" ] && [ -r "$c/status" ] && bat="$c" && break
    done
    [ -n "$bat" ] || { echo '{"text":""}'; exit 0; }
    cap=$(<"$bat/capacity")
    st=$(<"$bat/status")
    icons=(${g "f244"} ${g "f243"} ${g "f242"} ${g "f241"} ${g "f240"})
    i=$((cap / 21))
    [ "$i" -le 4 ] || i=4
    case "$st" in
      Charging) icon=${g "f0e7"} ;;
      Full | "Not charging") icon=${g "f1e6"} ;;
      *) icon=''${icons[$i]} ;;
    esac
    class=good
    if [ "$cap" -le 20 ]; then class=critical; elif [ "$cap" -le 40 ]; then class=warning; fi
    [ "$st" != Charging ] || class=charging
    echo "{\"text\":\"$icon $cap%\",\"class\":\"$class\",\"tooltip\":\"$st\",\"percentage\":$cap}"
  '';
  backlight = pkgs.writeShellScript "nox-status-backlight" ''
    # brightnessctl -m: device,class,current,percent,max
    pct=$(${pkgs.brightnessctl}/bin/brightnessctl -m -c backlight 2>/dev/null | ${pkgs.coreutils}/bin/cut -d, -f4)
    [ -n "$pct" ] || { echo '{"text":""}'; exit 0; }
    echo "{\"text\":\"${g "f185"} $pct\"}"
  '';
  # As dom0's user (its PipeWire)
  volume = pkgs.writeShellScript "nox-status-volume" ''
    vol=$(${wpctl} get-volume @DEFAULT_AUDIO_SINK@) || { echo '{"text":""}'; exit 0; }
    case "$vol" in
      *MUTED*)
        echo "{\"text\":\"${g "f466"} mute\",\"class\":\"muted\"}"
        exit 0
        ;;
    esac
    pct=$(echo "$vol" | ${pkgs.gawk}/bin/awk '{ printf "%d", $2 * 100 + 0.5 }')
    if [ "$pct" -lt 34 ]; then icon=${g "f026"}; elif [ "$pct" -lt 67 ]; then icon=${g "f027"}; else icon=${g "f028"}; fi
    echo "{\"text\":\"$icon $pct%\",\"percentage\":$pct}"
  '';
}
