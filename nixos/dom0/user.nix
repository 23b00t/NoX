# dom0's user: the account (wheel; not a trusted Nix user: what it copies
# into the store needs a signature dom0 trusts, see dom0-update), the desktop session
# greetd logs in automatically at boot (the LUKS passphrase is the login; Mod+Alt+L
# locks); the input proxy, the nox-rpc questions and the VNC sockets
# (xen-dom0.nix) run as this user.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.nox) user;
  greeterTty = "/dev/tty${toString config.services.greetd.settings.terminal.vt}";

  # Plymouth locks every termios flag of the console (TIOCSLCKTRMIOS) and
  # does not unlock it when it quits: agreety's "no echo" for the password
  # was undone by the kernel and the password showed in clear text on tty1
  # (2026-12-04; plymouth issue #8, agetty clears the lock the same way)
  ttyUnlock = pkgs.writeCBin "nox-tty-unlock" ''
    #include <fcntl.h>
    #include <stdio.h>
    #include <string.h>
    #include <sys/ioctl.h>
    #include <termios.h>
    int main(int argc, char **argv) {
      struct termios none;
      int fd;
      if (argc != 2) {
        fprintf(stderr, "usage: nox-tty-unlock <tty>\n");
        return 2;
      }
      fd = open(argv[1], O_RDWR | O_NOCTTY | O_NONBLOCK);
      memset(&none, 0, sizeof none);
      if (fd < 0 || ioctl(fd, TIOCSLCKTRMIOS, &none) < 0) {
        perror(argv[1]);
        return 1;
      }
      return 0;
    }
  '';
in
{
  options.nox.user = lib.mkOption {
    type = lib.types.str;
    default = "user";
    description = "dom0's user: its account (wheel, not a trusted Nix user), autologin into the desktop session, input proxy (xen-usb), nox-rpc questions, VNC sockets.";
  };

  config = {
    # uid 1000: /run/user/1000 and owner 1000:100 of the relay, audio,
    # screencast and agent sockets (xen-dom0.nix, rpc.nix, …) assume it
    users.users.${user} = {
      uid = 1000;
      isNormalUser = true;
      extraGroups = [ "wheel" ];
    };

    # greetd: at boot it starts the session
    # (initial_session; its command comes with the compositor,
    # desktop/niri.nix) logged in as the user, the LUKS passphrase being the
    # login; after logging out the text greeter agreety asks for user and
    # password and starts the same session. No restart of greetd (the
    # module's default with initial_session): it would log in again
    services.greetd = {
      enable = true;
      useTextGreeter = true;
      settings = {
        initial_session.user = user;
        default_session.command = "${pkgs.greetd}/bin/agreety --cmd ${config.services.greetd.settings.initial_session.command}";
      };
    };
    # After plymouth-quit-wait (the module's ordering): Plymouth is gone
    systemd.services.greetd.serviceConfig.ExecStartPre = [
      "-${ttyUnlock}/bin/nox-tty-unlock ${greeterTty}"
    ];
  };
}
