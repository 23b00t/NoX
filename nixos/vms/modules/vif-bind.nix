# Client vifs of a driver domain (sys-firewall, sys-usb) bound to their
# guest's addresses: on the listed bridges a frame from a vif must carry the
# MAC dom0 gave that vif (the backend's xenstore entry, written by the
# toolstack, not by the guest) and, for IPv4 and ARP, a sender MAC/IP pair
# of `pairs` (the registry's, by the domain's index). Without it a VM could
# send with another VM's or an unused address and get past rules keyed on
# the source address (sys-firewall's `egress`, sys-usb's usbip clients).
# Fail-closed: a vif not (yet) in the port set sends nothing there; only
# IPv4 and ARP pass.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.vif-bind;
  bridges = "{ ${lib.concatMapStringsSep ", " (b: ''"${b}"'') cfg.bridges} }";
  # vif-bind add <vif> | del <vif> | sync: the table's port set
  bind = pkgs.writeShellScript "vif-bind" ''
    set -u
    PATH=${
      lib.makeBinPath [
        pkgs.nftables
        pkgs.coreutils
        pkgs.gnugrep
        config.microvm.xen.package
      ]
    }
    add() {
      local mac
      # netback's name: vif<frontend domid>.<device id>
      [[ $1 =~ ^vif([0-9]+)\.([0-9]+)$ ]] || return 0
      mac="$(xenstore-read "backend/vif/''${BASH_REMATCH[1]}/''${BASH_REMATCH[2]}/mac")" || return 1
      mac="''${mac,,}"
      [[ $mac =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] || return 1
      nft add element bridge vif-bind ports "{ \"$1\" . $mac }"
    }
    del() {
      local e
      e="$(nft list set bridge vif-bind ports | grep -oE "\"$1\" \. ([0-9a-f]{2}:){5}[0-9a-f]{2}")" || return 0
      nft delete element bridge vif-bind ports "{ $e }"
    }
    case "''${1:-}" in
      add) add "$2" ;;
      del) del "$2" ;;
      sync)
        nft flush set bridge vif-bind ports
        for d in /sys/class/net/vif*; do
          [ -e "$d" ] || continue
          add "''${d##*/}" || echo "vif-bind: no MAC for ''${d##*/}" >&2
        done
        ;;
      *) exit 2 ;;
    esac
  '';
in
{
  options.services.vif-bind = {
    bridges = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Bridges whose vifs are bound to their MAC (xenstore) and MAC/IP pair (`pairs`).";
    };
    pairs = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            mac = lib.mkOption { type = lib.types.str; };
            ip = lib.mkOption { type = lib.types.str; };
          };
        }
      );
      default = [ ];
      description = "The MAC/IPv4 pairs that may send on `bridges`.";
    };
  };

  config = lib.mkIf (cfg.bridges != [ ]) {
    networking.nftables.tables.vif-bind = {
      family = "bridge";
      content = ''
        set ports {
          type ifname . ether_addr
        }
        set pairs {
          type ether_addr . ipv4_addr
          ${lib.optionalString (cfg.pairs != [ ])
            "elements = { ${lib.concatMapStringsSep ", " (p: "${p.mac} . ${p.ip}") cfg.pairs} }"
          }
        }
        chain prerouting {
          type filter hook prerouting priority filter - 10; policy accept;
          meta ibrname ${bridges} iifname . ether saddr != @ports drop
          meta ibrname ${bridges} ether type ip ether saddr . ip saddr != @pairs drop
          meta ibrname ${bridges} ether type arp arp saddr ether . arp saddr ip != @pairs drop
          meta ibrname ${bridges} ether type != { ip, arp } drop
        }
      '';
    };

    # A new vif goes into the port set as netback creates it, a gone one out;
    # after a (re)load of the rules the set is filled from the vifs there
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="net", KERNEL=="vif*", RUN+="${bind} add %k"
      ACTION=="remove", SUBSYSTEM=="net", KERNEL=="vif*", RUN+="${bind} del %k"
    '';
    systemd.services.vif-bind-sync = {
      description = "Fill the vif-bind port set from the vifs there";
      wantedBy = [ "nftables.service" ];
      after = [ "nftables.service" ];
      partOf = [ "nftables.service" ];
      # A reload (flush ruleset) empties the set too
      unitConfig.ReloadPropagatedFrom = [ "nftables.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${bind} sync";
        ExecReload = "${bind} sync";
      };
    };
  };
}
