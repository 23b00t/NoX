# Input devices of dom0 for sys-gui (nox.gui.domain = "sys-gui-gpu"): sys-gui
# owns the GPU and runs niri, so the laptop's own keyboard, touchpad and
# hotkeys (dom0 drivers: i8042, I2C HID, WMI) have to get there. USB devices
# do not pass through dom0 (sys-usb to sys-gui, modules/xen-usb.nix).
#
# - verb `gui-input` (nox-rpc target `host`, only sys-gui): `list` answers
#   `eventN <name>` per forwardable device; `eventN` streams that device
#   (nox-input-send) until sys-gui hangs up. sys-gui's nox-gui-input
#   (vms/sys-gui/input.nix) turns each stream into a uinput device.
# - nox-input-send grabs the device (EVIOCGRAB): dom0's own keyboard handler
#   (VT, SysRq) no longer sees it while sys-gui has it, as in Qubes, where
#   the GUI domain owns the input. The grab ends with the process; a dead
#   sys-gui is noticed at the next event (the write fails).
# - Never forwarded: power button, sleep button, lid switch (logind handles
#   them here), uinput devices (xen-input-proxy, nox-input), devices without
#   keys, pointer or touch axes (switches, jacks). The group nox-input gets
#   exactly the event nodes udev tags as key/pointer/touchpad devices, minus
#   those names: dom0's user is no member of `input` (every device, also the
#   lid) and has no logind session whose ACL would open them.
#
# Stream format (x86_64, little endian, same ABI on both sides; the receiver,
# vms/sys-gui/input.nix, repeats the struct and validates every field):
#   struct hdr (1492 bytes): char magic[8] = "NOXINP01";
#     u16 bustype, vendor, product, version; char name[80] (NUL-terminated);
#     u32 evbits (bit = EV_*, only SYN KEY REL ABS), u32 propbits (INPUT_PROP_*);
#     u8 key[96], u8 rel[4], u8 abs[8] (bitmaps by code, as EVIOCGBIT);
#     struct { s32 min, max, fuzz, flat, res; } absinfo[64] (by ABS_* code,
#     used for the axes in abs[])
#   then raw struct input_event (24 bytes) until EOF.
# Not carried: LEDs, key repeat settings (the receiver's compositor repeats),
# MSC scancodes, switches, force feedback.
{
  config,
  lib,
  pkgs,
  vmRegistry,
  ...
}:
let
  send = pkgs.writeCBin "nox-input-send" ''
    #include <dirent.h>
    #include <errno.h>
    #include <fcntl.h>
    #include <linux/input.h>
    #include <stdint.h>
    #include <stdio.h>
    #include <string.h>
    #include <sys/ioctl.h>
    #include <unistd.h>

    struct hdr {
      char magic[8];
      uint16_t bustype, vendor, product, version;
      char name[80];
      uint32_t evbits, propbits;
      uint8_t key[96], rel[4], abs[8];
      struct { int32_t min, max, fuzz, flat, res; } absinfo[64];
    };
    _Static_assert(sizeof(struct hdr) == 1492, "header layout");

    #define BIT(a, n) (((a)[(n) / 8] >> ((n) % 8)) & 1)
    #define EVMASK ((1u << EV_SYN) | (1u << EV_KEY) | (1u << EV_REL) | (1u << EV_ABS))

    /* The rescue keys, evaluated here (sys-gui may hang): Ctrl+Alt+Backspace
       on a device of dom0 ends its stream with RESCUE, the handler restarts
       sys-gui. Left or right Ctrl and Alt */
    #define RESCUE 10
    static int ctrl, alt;
    static int rescue(const struct input_event *e, size_t n)
    {
      for (size_t i = 0; i < n; i++) {
        int down = e[i].value != 0;
        if (e[i].type != EV_KEY)
          continue;
        switch (e[i].code) {
        case KEY_LEFTCTRL: ctrl = down ? ctrl | 1 : ctrl & ~1; break;
        case KEY_RIGHTCTRL: ctrl = down ? ctrl | 2 : ctrl & ~2; break;
        case KEY_LEFTALT: alt = down ? alt | 1 : alt & ~1; break;
        case KEY_RIGHTALT: alt = down ? alt | 2 : alt & ~2; break;
        case KEY_BACKSPACE:
          if (e[i].value == 1 && ctrl && alt)
            return 1;
          break;
        }
      }
      return 0;
    }

    static int write_all(const void *buf, size_t len)
    {
      const char *p = buf;
      while (len > 0) {
        ssize_t n = write(1, p, len);
        if (n < 0 && errno == EINTR)
          continue;
        if (n <= 0)
          return -1;
        p += n;
        len -= n;
      }
      return 0;
    }

    /* Fills h from the device (EVIOCG*); 0 if dom0 may forward it */
    static int describe(int fd, struct hdr *h)
    {
      struct input_id id;
      uint32_t ev = 0, prop = 0;

      memset(h, 0, sizeof(*h));
      memcpy(h->magic, "NOXINP01", 8);
      if (ioctl(fd, EVIOCGID, &id) < 0 || ioctl(fd, EVIOCGNAME(sizeof(h->name) - 1), h->name) < 0)
        return -1;
      ioctl(fd, EVIOCGBIT(0, sizeof(ev)), &ev);
      ioctl(fd, EVIOCGPROP(sizeof(prop)), &prop);
      if (!strcmp(h->name, "Power Button") || !strcmp(h->name, "Sleep Button")
          || !strcmp(h->name, "Lid Switch") || !strncmp(h->name, "xen-input-proxy ", 16)
          || !strncmp(h->name, "nox-input ", 10) || id.bustype == BUS_VIRTUAL)
        return -1;
      if (!(ev & ((1u << EV_KEY) | (1u << EV_REL) | (1u << EV_ABS))) || (prop & (1u << INPUT_PROP_ACCELEROMETER)))
        return -1;
      h->bustype = id.bustype;
      h->vendor = id.vendor;
      h->product = id.product;
      h->version = id.version;
      h->evbits = ev & EVMASK;
      h->propbits = prop & 0x7f;
      if (ev & (1u << EV_KEY))
        ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(h->key)), h->key);
      if (ev & (1u << EV_REL))
        ioctl(fd, EVIOCGBIT(EV_REL, 2), h->rel);
      if (ev & (1u << EV_ABS)) {
        ioctl(fd, EVIOCGBIT(EV_ABS, sizeof(h->abs)), h->abs);
        for (int a = 0; a <= ABS_MAX; a++) {
          struct input_absinfo ai;
          if (BIT(h->abs, a) && ioctl(fd, EVIOCGABS(a), &ai) == 0) {
            h->absinfo[a].min = ai.minimum;
            h->absinfo[a].max = ai.maximum;
            h->absinfo[a].fuzz = ai.fuzz;
            h->absinfo[a].flat = ai.flat;
            h->absinfo[a].res = ai.resolution;
          }
        }
      }
      return 0;
    }

    static int list(void)
    {
      struct dirent *de;
      DIR *d = opendir("/dev/input");
      if (!d)
        return 1;
      while ((de = readdir(d))) {
        char path[300], name[80];
        struct hdr h;
        int fd;
        if (strncmp(de->d_name, "event", 5))
          continue;
        snprintf(path, sizeof(path), "/dev/input/%s", de->d_name);
        fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0)
          continue;
        if (describe(fd, &h) == 0) {
          size_t i;
          for (i = 0; h.name[i] && i < sizeof(name) - 1; i++)
            name[i] = strchr("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:-", h.name[i]) ? h.name[i] : '_';
          name[i] = 0;
          printf("%s %s\n", de->d_name, name);
        }
        close(fd);
      }
      closedir(d);
      return 0;
    }

    int main(int argc, char **argv)
    {
      struct hdr h;
      struct input_event ev[64];
      char path[300];
      int fd;

      if (argc == 2 && !strcmp(argv[1], "--list"))
        return list();
      /* events on stdin instead of a device: exit RESCUE once they hold the
         rescue keys (tests rescue()) */
      if (argc == 2 && !strcmp(argv[1], "--rescue-test")) {
        ssize_t n;
        while ((n = read(0, ev, sizeof(ev))) > 0)
          if (rescue(ev, n / sizeof(ev[0])))
            return RESCUE;
        return 0;
      }
      if (argc == 2 && !strcmp(argv[1], "--selftest")) {
        /* a made-up touchpad and keyboard key, no device (tests the format) */
        memset(&h, 0, sizeof(h));
        memcpy(h.magic, "NOXINP01", 8);
        strcpy(h.name, "selftest pad");
        h.bustype = BUS_I2C; h.vendor = 0x4f3; h.product = 0x30fd; h.version = 1;
        h.evbits = EVMASK; h.propbits = (1u << INPUT_PROP_POINTER) | (1u << INPUT_PROP_BUTTONPAD);
        h.key[BTN_LEFT / 8] |= 1 << (BTN_LEFT % 8);
        h.key[KEY_A / 8] |= 1 << (KEY_A % 8);
        h.key[KEY_POWER / 8] |= 1 << (KEY_POWER % 8);
        h.abs[ABS_X / 8] |= 1 << (ABS_X % 8);
        h.abs[ABS_MT_SLOT / 8] |= 1 << (ABS_MT_SLOT % 8);
        h.absinfo[ABS_X].max = 3000; h.absinfo[ABS_X].fuzz = 4; h.absinfo[ABS_X].res = 12;
        h.absinfo[ABS_MT_SLOT].max = 4;
        memset(ev, 0, sizeof(ev));
        ev[0].type = EV_KEY; ev[0].code = KEY_A; ev[0].value = 1;
        ev[1].type = EV_ABS; ev[1].code = ABS_X; ev[1].value = 1500;
        ev[2].type = EV_KEY; ev[2].code = KEY_POWER; ev[2].value = 1;
        ev[3].type = EV_MSC; ev[3].code = MSC_SCAN; ev[3].value = 30;
        ev[4].type = EV_SYN; ev[4].code = SYN_REPORT;
        return write_all(&h, sizeof(h)) || write_all(ev, 5 * sizeof(ev[0])) ? 1 : 0;
      }
      /* only eventN: the name is checked against what describe() allows */
      if (argc != 2 || strncmp(argv[1], "event", 5) || !argv[1][5] || strspn(argv[1] + 5, "0123456789") != strlen(argv[1] + 5)) {
        fprintf(stderr, "usage: nox-input-send eventN | --list\n");
        return 2;
      }
      snprintf(path, sizeof(path), "/dev/input/%s", argv[1]);
      fd = open(path, O_RDONLY | O_CLOEXEC);
      if (fd < 0) {
        perror(path);
        return 1;
      }
      if (describe(fd, &h) < 0) {
        fprintf(stderr, "%s: not forwardable\n", argv[1]);
        return 3;
      }
      if (ioctl(fd, EVIOCGRAB, 1) < 0) {
        perror("EVIOCGRAB");
        return 1;
      }
      if (write_all(&h, sizeof(h)) < 0)
        return 1;
      for (;;) {
        ssize_t n = read(fd, ev, sizeof(ev));
        if (n < 0 && errno == EINTR)
          continue;
        if (n <= 0)
          return 1;
        /* before the write: the write blocks once a hung sys-gui stops reading */
        if (rescue(ev, n / sizeof(ev[0])))
          return RESCUE;
        if (write_all(ev, n - n % sizeof(ev[0])) < 0)
          return 1;
      }
    }
  '';
in
{
  config = lib.mkIf (vmRegistry.guiDomain == "sys-gui-gpu") {
    users.groups.nox-input = { };
    users.users.${config.services.nox-rpc.host.user}.extraGroups = [ "nox-input" ];

    # After 60-input-id (ID_INPUT_*); the names stay with root:input
    services.udev.extraRules = ''
      SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="Power Button|Sleep Button|Lid Switch|xen-input-proxy *|nox-input *", GOTO="nox_input_end"
      SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_KEY}=="1", GROUP="nox-input", MODE="0640"
      SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_MOUSE}=="1", GROUP="nox-input", MODE="0640"
      SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_TOUCHPAD}=="1", GROUP="nox-input", MODE="0640"
      LABEL="nox_input_end"
    '';

    services.nox-rpc.host = {
      handlers.gui-input = ''
        if [ "$source" != sys-gui ]; then
          echo "error: only sys-gui"
          exit 1
        fi
        IFS= read -r req || exit 1
        if [ "$req" = list ]; then
          exec ${send}/bin/nox-input-send --list
        fi
        [[ "$req" =~ ^event[0-9]+$ ]] || { echo "error: unknown verb"; exit 1; }
        rc=0
        ${send}/bin/nox-input-send "$req" || rc=$?
        # Ctrl+Alt+Backspace (nox-input-send RESCUE): sys-gui again, also when
        # it hangs (the stop destroys it after its timeout); the grab ended
        # with the process. The sudo rule of gui-domain.nix (VM units)
        if [ "$rc" = 10 ]; then
          echo "$req: Ctrl+Alt+Backspace, restarting sys-gui" >&2
          sudo -n /run/current-system/sw/bin/systemctl restart microvm@sys-gui.service >&2
        fi
        exit "$rc"
      '';
      policy = lib.mkBefore [
        {
          service = "gui-input";
          source = "sys-gui";
          target = "host";
          action = "allow";
        }
        # sys-gui runs the USB input proxy (modules/xen-usb.nix); sys-usb's
        # handler lets it ask for `inputs` and `input` only
        {
          service = "usb";
          source = "sys-gui";
          target = "sys-usb";
          action = "allow";
        }
      ];
    };
  };
}
