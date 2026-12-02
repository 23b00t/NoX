# nox-relay: Unix sockets between dom0 and guests over one vchan per guest.
#
# - guest: offers the vchan to dom0 (server side, xenstore path below its own
#   /local/domain/<id>), runs as root (needs the Xen grant/event devices)
# - host (dom0): one client per guest, reconnects when the guest restarts
#   (new domain id)
#
# Rules per side: `listen.<service>` creates a local socket whose connections
# open <service> at the peer; `serve.<service>` lets the peer open <service>,
# connected to a local socket. A peer reaches nothing but its `serve` list.
# `grants`: the grant broker for wprs' pixel buffers (crates/nox-relay
# grants.rs): guest side shares pages read-only with dom0, host side maps that
# guest's grants; clients get only the fd, never the Xen devices.
{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.nox-relay;

  listenOpts = {
    options = {
      path = lib.mkOption {
        type = lib.types.str;
        description = "Socket to create on this side.";
      };
      mode = lib.mkOption {
        type = lib.types.strMatching "[0-7]{3,4}";
        default = "0600";
        description = "Socket permissions (octal).";
      };
      owner = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[0-9]+:[0-9]+");
        default = null;
        example = "1000:100";
        description = "Numeric uid:gid of the socket.";
      };
    };
  };

  rulesOpts = {
    listen = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule listenOpts);
      default = { };
      description = "Services this side opens at the peer, by local socket.";
    };
    serve = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Services the peer may open, mapped to local sockets.";
    };
    grants = lib.mkOption {
      type = lib.types.nullOr (lib.types.submodule listenOpts);
      default = null;
      description = "Socket of the grant broker for wprs' pixel buffers (guest: wprsd, host: wprsc), null: none.";
    };
  };

  configFile =
    name: rules:
    pkgs.writeText "nox-relay-${name}.conf" (
      lib.concatStrings (
        lib.mapAttrsToList (
          service: l:
          "listen ${service} ${l.path} mode=${l.mode}"
          + lib.optionalString (l.owner != null) " owner=${l.owner}"
          + "\n"
        ) rules.listen
        ++ lib.mapAttrsToList (service: path: "serve ${service} ${path}\n") rules.serve
        ++ lib.optional (rules.grants != null) (
          "grants ${rules.grants.path} mode=${rules.grants.mode}"
          + lib.optionalString (rules.grants.owner != null) " owner=${rules.grants.owner}"
          + "\n"
        )
      )
    );

  exe = "${cfg.package}/bin/nox-relay";
in
{
  options.services.nox-relay = {
    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.nox-relay;
      defaultText = lib.literalExpression "nox.packages.\${system}.nox-relay";
      description = "nox-relay package.";
    };

    guest = {
      enable = lib.mkEnableOption "the guest side of nox-relay";
      peer = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 0;
        description = "Domain id allowed to connect (dom0).";
      };
      path = lib.mkOption {
        type = lib.types.str;
        default = "data/nox-relay";
        description = "Xenstore path of the vchan, relative to /local/domain/<own id>.";
      };
    }
    // rulesOpts;

    # GUI domain (registry `guivm`): a second vchan straight between two
    # guests (an app VM's wprsd and sys-gui's wprsc), not through dom0. A
    # guest cannot look up another domain's id: dom0 writes it to a key
    # the guest may only read (dom0/gui-domain.nix); the relay starts over
    # when it changes (the peer restarted)
    peers = lib.mkOption {
      default = { };
      description = "Relays to other guests, one unit `nox-relay-<name>` each.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            role = lib.mkOption {
              type = lib.types.enum [
                "server"
                "client"
              ];
              description = "server: offers the vchan below its own /local/domain/<id>; client: connects to the peer's.";
            };
            peerKey = lib.mkOption {
              type = lib.types.str;
              example = "nox-gui/peer";
              description = "Xenstore key (relative: below the own /local/domain/<id>) holding the peer's domain id, written by dom0.";
            };
            path = lib.mkOption {
              type = lib.types.str;
              example = "data/nox-relay-gui";
              description = "Xenstore path of the vchan, relative to the server's /local/domain/<id>.";
            };
          }
          // rulesOpts;
        }
      );
    };
    xenPackage = lib.mkOption {
      type = lib.types.package;
      description = "Xen tools providing `xenstore-read` (only for `peers`).";
    };

    host = {
      enable = lib.mkEnableOption "the dom0 side of nox-relay";
      xenPackage = lib.mkOption {
        type = lib.types.package;
        default = config.virtualisation.xen.package;
        defaultText = lib.literalExpression "config.virtualisation.xen.package";
        description = "Xen tools providing `xl` (domain id lookup).";
      };
      guests = lib.mkOption {
        default = { };
        description = "Guests to connect to, by name.";
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, ... }:
            {
              options = {
                domain = lib.mkOption {
                  type = lib.types.str;
                  default = name;
                  description = "Xen domain name of the guest.";
                };
                path = lib.mkOption {
                  type = lib.types.str;
                  default = "data/nox-relay";
                  description = "The guest's `guest.path`.";
                };
              }
              // rulesOpts;
            }
          )
        );
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.guest.enable {
      boot.kernelModules = [
        "xen-gntdev"
        "xen-gntalloc"
        "xen-evtchn"
      ];
      systemd.services.nox-relay = {
        description = "nox-relay (guest side)";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-modules-load.service" ];
        # Exits when dom0's side goes away; a fresh ring for the next client
        serviceConfig = {
          ExecStart = "${exe} --role server --peer ${toString cfg.guest.peer} --path ${cfg.guest.path} --config ${configFile "guest" cfg.guest}";
          Restart = "always";
          RestartSec = 1;
        };
        unitConfig.StartLimitIntervalSec = 0;
      };
    })

    (lib.mkIf (cfg.peers != { }) {
      boot.kernelModules = [
        "xen-gntdev"
        "xen-gntalloc"
        "xen-evtchn"
      ];
      systemd.services = lib.mapAttrs' (
        name: p:
        lib.nameValuePair "nox-relay-${name}" {
          description = "nox-relay ${name} (${p.role}, peer from xenstore ${p.peerKey})";
          wantedBy = [ "multi-user.target" ];
          after = [ "systemd-modules-load.service" ];
          path = [ cfg.xenPackage ];
          script = ''
            key=${lib.escapeShellArg p.peerKey}
            # Watched, not polled: every fork costs a guest with many peers
            # (sys-gui, sys-audio: one unit per VM, 2026-11-30). The watch (an
            # absolute path) runs before the first read, so no change is
            # missed; its first event comes at once
            home="/local/domain/$(xenstore-read domid)"
            coproc watch { exec xenstore-watch "$home/$key" 2>/dev/null; }
            # (as fd 3: a coproc's own descriptors don't reach the subshell below)
            exec 3<&"''${watch[0]}"
            wait_change() { read -r _ <&3 || sleep 5; }
            until peer="$(xenstore-read "$key" 2>/dev/null)" && [[ "$peer" =~ ^[0-9]+$ ]]; do
              wait_change
            done
            ${exe} --role ${p.role} --peer "$peer" \
              --path ${
                if p.role == "server" then
                  lib.escapeShellArg p.path
                else
                  "\"/local/domain/$peer/\"${lib.escapeShellArg p.path}"
              } \
              --config ${configFile name p} &
            pid=$!
            # A new peer id (the peer restarted): start over with it. A guest
            # may not read the peer's xenstore directory, so a hard-killed
            # peer is only noticed here
            (
              while true; do
                wait_change
                # (a failed read is no new id)
                if now="$(xenstore-read "$key" 2>/dev/null)" && [ "$now" != "$peer" ]; then
                  break
                fi
              done
              kill "$pid" 2>/dev/null
            ) &
            wait "$pid"
          '';
          serviceConfig = {
            Restart = "always";
            RestartSec = 1;
          };
          unitConfig.StartLimitIntervalSec = 0;
        }
      ) cfg.peers;
    })

    (lib.mkIf cfg.host.enable {
      # Read by the relay when it connects (script below)
      environment.etc = lib.mapAttrs' (
        name: g: lib.nameValuePair "nox-relay/${name}.conf" { source = configFile name g; }
      ) cfg.host.guests;

      systemd.services = lib.mapAttrs' (
        name: g:
        lib.nameValuePair "nox-relay-${name}" {
          description = "nox-relay to ${g.domain}";
          wantedBy = [ "multi-user.target" ];
          # Not restarted by a rebuild: that cut every wprsc of the guest and
          # its windows vanished (the apps kept running). A connected relay
          # keeps its config until the guest restarts (both sides exit when
          # the peer goes away, Restart=always picks up the new unit); a relay
          # still waiting for its guest reads the current one from /etc when
          # it connects
          restartIfChanged = false;
          path = [ cfg.host.xenPackage ];
          # The domain id changes with every guest start: look it up each time
          script = ''
            until domid="$(xl domid ${lib.escapeShellArg g.domain} 2>/dev/null)"; do
              sleep 3
            done
            # Resolved only now, so a relay that waited across a switch takes
            # the current generation; the store path in /proc/<pid>/cmdline
            # shows which config it loaded (nox doctor compares it)
            conf="$(readlink -f /etc/nox-relay/${name}.conf)"
            exec ${exe} --role client --peer "$domid" \
              --path "/local/domain/$domid/${g.path}" --config "$conf" \
              --ready-file /run/nox-relay/${name}.ready
          '';
          serviceConfig = {
            Restart = "always";
            RestartSec = 2;
            # /run/nox-relay/<guest>.ready exists while the guest is connected
            # (boot order, uplink readiness); gone with the relay
            RuntimeDirectory = "nox-relay";
            RuntimeDirectoryPreserve = true;
            ExecStopPost = "${pkgs.coreutils}/bin/rm -f /run/nox-relay/${name}.ready";
          };
          unitConfig.StartLimitIntervalSec = 0;
        }
      ) cfg.host.guests;
    })
  ];
}
