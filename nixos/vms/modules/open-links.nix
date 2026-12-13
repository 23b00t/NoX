# Links of this VM open in another domain (registry `links`, nox.links;
# dom0 side: dom0/open-links.nix). `nox-open-url` is the VM's handler for
# http(s) (xdg-open, `$BROWSER`): it sends the link over the relay service
# `open-url` to dom0, which opens it in the target's browser or its
# disposable (dom0's menu) and answers `ok`, `cancelled` (no choice in the
# menu; nothing to report) or `error: …`. Links to the
# VM itself (localhost) and anything that is no http(s) link stay here, in
# the VM's own browser (common-config `browser`) if it has one.
{
  lib,
  pkgs,
  config,
  vmRegistry,
  ...
}:
let
  vmName = lib.removeSuffix "-vm" (config.networking.hostName or "");
  vm = vmRegistry.byName.${vmName} or { };
  wprs = config.systemd.user.services ? wprsd;
  enabled = config.microvm.hypervisor == "xen" && wprs && (vm.links or false);
  browser = config.services.common-config.browser or null;
  socket = "/run/nox-open-url.sock";

  openUrl = pkgs.writeShellScriptBin "nox-open-url" ''
    set -u
    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.glib
        pkgs.libnotify
        pkgs.socat
      ]
    }:$PATH
    url="''${1:-}"
    say() {
      notify-send -a Links "Link" "$1" 2>/dev/null || echo "nox-open-url: $1" >&2
    }
    # Printable and short in the notification
    shown="$(printf '%s' "$url" | tr -d '\000-\037\177' | head -c 120)"

    # Here, in the VM's own browser
    local_open() {
      ${
        if browser == null then
          ''
            say "Not opened, no browser in ${vmName}: $shown"
            exit 1
          ''
        else
          ''
            IFS=: read -ra dirs <<<"''${XDG_DATA_DIRS:-/run/current-system/sw/share}"
            for d in "''${dirs[@]}" /etc/profiles/per-user/"$USER"/share /run/current-system/sw/share; do
              f="$d/applications/${browser}"
              if [ -f "$f" ]; then
                # In a scope of its own: gio exits at once, and the browser
                # must not end with the caller's unit (an app started over RPC)
                /run/current-system/sw/bin/systemd-run --user --scope --collect --quiet -- gio launch "$f" "$url" ||
                  exec gio launch "$f" "$url"
                exit 0
              fi
            done
            say "Not opened, ${browser} not found: $shown"
            exit 1
          ''
      }
    }

    # The scheme in any case, also without `//` (browsers take
    # `https:host` as remote): such odd forms go to dom0, which refuses
    # what is not `http(s)://…`
    case "''${url,,}" in
      http:* | https:*) ;;
      # file://, paths and other schemes never leave the VM
      *) local_open ;;
    esac

    # The host part: no user info, no port, lower case; `\` ends it like
    # `/` (browsers read `http://a\@localhost` as host a)
    hostport="''${url#*://}"
    hostport="''${hostport%%[/?#\\]*}"
    hostport="''${hostport##*@}"
    case "$hostport" in
      \[*) host="''${hostport%%]*}]" ;;
      *) host="''${hostport%%:*}" ;;
    esac
    host="''${host,,}"
    if [[ "$host" =~ ^(localhost|.+\.localhost|127(\.[0-9]{1,3}){3}|0\.0\.0\.0|\[::1\])$ ]]; then
      local_open
    fi

    if [ "''${#url}" -gt 8192 ] || [[ "$url" =~ [[:space:][:cntrl:]] ]]; then
      say "Not opened (too long or with control characters): $shown"
      exit 1
    fi
    # dom0 answers once the browser got the link (or the menu there was
    # left without a choice): booting a disposable takes a while
    answer="$(printf '%s\n' "$url" | timeout 240 socat -t 240 - UNIX-CONNECT:${socket} 2>&1)"
    case "$answer" in
      ok* | cancelled*) exit 0 ;;
      *)
        say "Not opened: ''${answer:-no answer from dom0}"
        exit 1
        ;;
    esac
  '';

  desktopItem = pkgs.makeDesktopItem {
    name = "nox-open-url";
    # no target name here: changing nox.links.vm only changes dom0
    desktopName = "Open link in another VM";
    exec = "nox-open-url %u";
    noDisplay = true;
    mimeTypes = [
      "x-scheme-handler/http"
      "x-scheme-handler/https"
    ];
  };
in
{
  config = lib.mkIf enabled {
    services.nox-relay.guest.listen.open-url = {
      path = socket;
      owner = "1000:100";
    };

    environment.systemPackages = [
      openUrl
      desktopItem
    ];

    # Over the browser common-config sets for these two
    xdg.mime.defaultApplications = lib.genAttrs [
      "x-scheme-handler/http"
      "x-scheme-handler/https"
    ] (_: lib.mkForce "nox-open-url.desktop");

    # CLI tools (gh auth login, Python's webbrowser): shells and the apps
    # dom0 starts
    environment.sessionVariables.BROWSER = "nox-open-url";
    services.nox-rpc.guest.apps.environment.BROWSER = "nox-open-url";
  };
}
