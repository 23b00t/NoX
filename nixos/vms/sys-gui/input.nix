# sys-gui-gpu: the input devices reach this domain (it has the GPU and runs
# niri, so dom0's keyboard and touchpad and the USB devices of sys-usb come
# here as uinput devices; libinput/niri use them like real ones):
# - nox-gui-input: dom0's built-in devices over the verb `gui-input`
#   (dom0/gui-input.nix has the stream format, the device selection and why
#   dom0 grabs them). nox-input-recv validates the header, mirrors the device
#   and passes on only the events it announced.
# - nox-gui-usb-input: the USB keyboards and mice of sys-usb, straight from
#   there (nox-rpc `usb`, allowed from sys-gui for `inputs` and `input` only,
#   vms/sys-usb): xen-usb.nix's loop, which does not run in dom0 in this
#   mode. Only the registry whitelist (owner `host`); `nox usb allow-input`
#   keeps its state in dom0 and does not reach here.
# Both run as `user` (owner of the rpc socket) with the group uinput, as
# dom0's xen-input-proxy: no root needed for /dev/uinput.
{
  config,
  lib,
  pkgs,
  vmRegistry,
  ...
}:
let
  rpc = "${config.services.nox-rpc.package}/bin/nox-rpc";
  links = import ../usb-links.nix { inherit lib vmRegistry; };
  whitelist = lib.concatMapStringsSep " " (d: "${d.vendorId}:${d.productId}") links.inputDevices;
  usbRecv = import ../../modules/xen-input-recv.nix { inherit pkgs; };

  recv = pkgs.writeCBin "nox-input-recv" ''
    #include <errno.h>
    #include <fcntl.h>
    #include <linux/uinput.h>
    #include <stdint.h>
    #include <stdio.h>
    #include <string.h>
    #include <sys/ioctl.h>
    #include <unistd.h>

    /* dom0/gui-input.nix describes the stream; this struct must match */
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

    static struct hdr h;
    static int dry;

    static int fail(const char *why)
    {
      fprintf(stderr, "nox-input-recv: %s\n", why);
      return 1;
    }

    static int read_full(void *buf, size_t len)
    {
      char *p = buf;
      while (len > 0) {
        ssize_t n = read(0, p, len);
        if (n < 0 && errno == EINTR)
          continue;
        if (n <= 0)
          return -1;
        p += n;
        len -= n;
      }
      return 0;
    }

    /* No power, sleep, wakeup, radio keys or SysRq (as xen-input-recv): logind
       and the kernel act on those, they stay with dom0 */
    static int key_denied(int code)
    {
      switch (code) {
      case KEY_SYSRQ: case KEY_POWER: case KEY_SLEEP: case KEY_WAKEUP:
      case KEY_SUSPEND: case KEY_RFKILL: case KEY_BLUETOOTH: case KEY_WLAN:
      case KEY_UWB: case KEY_WWAN:
        return 1;
      }
      return 0;
    }

    /* Checks the header and clears what is not allowed; 0 = usable */
    static int validate(void)
    {
      size_t i;

      if (memcmp(h.magic, "NOXINP01", 8))
        return fail("bad magic");
      for (i = 0; i < sizeof(h.name) && h.name[i]; i++)
        if (h.name[i] < 0x20 || h.name[i] > 0x7e)
          return fail("bad name");
      if (i == sizeof(h.name))
        return fail("name not terminated");
      if ((h.evbits & ~EVMASK) || !(h.evbits & ((1u << EV_KEY) | (1u << EV_REL) | (1u << EV_ABS))))
        return fail("event types");
      if (h.propbits & ~0x7fu)
        return fail("properties");
      if (!(h.evbits & (1u << EV_KEY)))
        memset(h.key, 0, sizeof(h.key));
      for (i = 0; i <= KEY_MAX; i++)
        if (key_denied(i))
          h.key[i / 8] &= ~(1 << (i % 8));
      if (!(h.evbits & (1u << EV_REL)))
        memset(h.rel, 0, sizeof(h.rel));
      /* REL_MAX is 0x0f: only the first two bytes may carry bits */
      if (h.rel[2] || h.rel[3])
        return fail("rel codes");
      if (!(h.evbits & (1u << EV_ABS)))
        memset(h.abs, 0, sizeof(h.abs));
      for (i = 0; i <= ABS_MAX; i++) {
        int64_t lo = h.absinfo[i].min, hi = h.absinfo[i].max;
        if (!BIT(h.abs, i))
          continue;
        if (lo > hi || lo < -(1 << 24) || hi > (1 << 24)
            || h.absinfo[i].fuzz < 0 || h.absinfo[i].fuzz > (1 << 20)
            || h.absinfo[i].flat < 0 || h.absinfo[i].flat > (1 << 20)
            || h.absinfo[i].res < 0 || h.absinfo[i].res > (1 << 16)
            || (i == ABS_MT_SLOT && (lo != 0 || hi > 63)))
          return fail("abs range");
      }
      return 0;
    }

    static int allowed(const struct input_event *e)
    {
      switch (e->type) {
      case EV_SYN: return e->code == SYN_REPORT;
      case EV_KEY: return e->code <= KEY_MAX && BIT(h.key, e->code) && (e->value == 0 || e->value == 1);
      case EV_REL: return e->code <= REL_MAX && BIT(h.rel, e->code);
      case EV_ABS: return e->code <= ABS_MAX && BIT(h.abs, e->code);
      }
      return 0;
    }

    static void show(void)
    {
      printf("name=%s id=%04x:%04x:%04x:%04x ev=%#x prop=%#x\n", h.name, h.bustype, h.vendor,
             h.product, h.version, h.evbits, h.propbits);
      printf("keys:");
      for (int i = 0; i <= KEY_MAX; i++)
        if (BIT(h.key, i))
          printf(" %d", i);
      printf("\nrel:");
      for (int i = 0; i <= REL_MAX; i++)
        if (BIT(h.rel, i))
          printf(" %d", i);
      printf("\n");
      for (int i = 0; i <= ABS_MAX; i++)
        if (BIT(h.abs, i))
          printf("abs %d: min=%d max=%d fuzz=%d flat=%d res=%d\n", i, h.absinfo[i].min,
                 h.absinfo[i].max, h.absinfo[i].fuzz, h.absinfo[i].flat, h.absinfo[i].res);
    }

    static int create(const char *label)
    {
      struct uinput_setup setup;
      int fd = open("/dev/uinput", O_WRONLY | O_CLOEXEC);

      if (fd < 0) {
        perror("open /dev/uinput");
        return -1;
      }
      for (int t = 0; t < 32; t++)
        if (h.evbits & (1u << t))
          ioctl(fd, UI_SET_EVBIT, t);
      for (int i = 0; i <= KEY_MAX; i++)
        if (BIT(h.key, i))
          ioctl(fd, UI_SET_KEYBIT, i);
      for (int i = 0; i <= REL_MAX; i++)
        if (BIT(h.rel, i))
          ioctl(fd, UI_SET_RELBIT, i);
      for (int i = 0; i <= ABS_MAX; i++) {
        struct uinput_abs_setup as;
        if (!BIT(h.abs, i))
          continue;
        memset(&as, 0, sizeof(as));
        as.code = i;
        as.absinfo.minimum = h.absinfo[i].min;
        as.absinfo.maximum = h.absinfo[i].max;
        as.absinfo.fuzz = h.absinfo[i].fuzz;
        as.absinfo.flat = h.absinfo[i].flat;
        as.absinfo.resolution = h.absinfo[i].res;
        ioctl(fd, UI_SET_ABSBIT, i);
        ioctl(fd, UI_ABS_SETUP, &as);
      }
      for (int p = 0; p < 7; p++)
        if (h.propbits & (1u << p))
          ioctl(fd, UI_SET_PROPBIT, p);
      memset(&setup, 0, sizeof(setup));
      setup.id.bustype = h.bustype;
      setup.id.vendor = h.vendor;
      setup.id.product = h.product;
      setup.id.version = h.version;
      snprintf(setup.name, UINPUT_MAX_NAME_SIZE, "nox-input %s", label);
      if (ioctl(fd, UI_DEV_SETUP, &setup) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) {
        perror("uinput setup");
        close(fd);
        return -1;
      }
      return fd;
    }

    int main(int argc, char **argv)
    {
      struct input_event ev;
      const char *label;
      int fd = -1, pending = 0;

      if (argc == 3 && !strcmp(argv[1], "--dry-run")) {
        dry = 1;
        label = argv[2];
      } else if (argc == 2) {
        label = argv[1];
      } else {
        fprintf(stderr, "usage: nox-input-recv [--dry-run] <label>\n");
        return 2;
      }
      if (strlen(label) > 60 || strspn(label, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:-") != strlen(label))
        return fail("bad label");
      if (read_full(&h, sizeof(h)) < 0)
        return fail("no header");
      if (validate())
        return 1;
      if (dry)
        show();
      else if ((fd = create(label)) < 0)
        return 1;

      while (read_full(&ev, sizeof(ev)) == 0) {
        struct input_event out;
        int ok = allowed(&ev);
        if (ev.type == EV_SYN && !pending)
          ok = 0;
        if (ok)
          pending = ev.type != EV_SYN;
        if (dry) {
          printf("%s type=%d code=%d value=%d\n", ok ? "pass" : "drop", ev.type, ev.code, ev.value);
          continue;
        }
        if (!ok)
          continue;
        memset(&out, 0, sizeof(out));
        out.type = ev.type;
        out.code = ev.code;
        out.value = ev.value;
        if (write(fd, &out, sizeof(out)) != sizeof(out))
          break;
      }
      if (fd >= 0) {
        ioctl(fd, UI_DEV_DESTROY);
        close(fd);
      }
      return 0;
    }
  '';

  # `<list>` as one stream per device; a stream that ended is started again.
  # The lines come from another domain: checked strictly
  builtin = pkgs.writeShellScript "nox-gui-input" ''
    PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    declare -A pids
    while true; do
      if list="$(printf 'list\n' | ${rpc} gui-input host)"; then
        while read -r ev label; do
          [[ "$ev" =~ ^event[0-9]+$ && "$label" =~ ^[A-Za-z0-9._:-]{1,60}$ ]] || continue
          if [ -z "''${pids[$ev]:-}" ] || ! kill -0 "''${pids[$ev]}" 2>/dev/null; then
            echo "forwarding $ev ($label)"
            printf '%s\n' "$ev" | ${rpc} gui-input host | ${recv}/bin/nox-input-recv "$label" &
            pids[$ev]=$!
          fi
        done <<<"$list"
      fi
      sleep 3
    done
  '';

  # xen-usb.nix's inputProxy without dom0's allow-input state and notification
  usbInput = pkgs.writeShellScript "nox-gui-usb-input" ''
    PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    whitelist=" ${whitelist} "
    declare -A pids
    while true; do
      if inputs="$(printf 'inputs\n' | ${rpc} usb sys-usb)"; then
        while read -r ev vp busid; do
          # Fields come from sys-usb (the last line is its `exit <rc>`)
          [[ "$ev" =~ ^event[0-9]+$ && "$vp" =~ ^[0-9a-f]{4}:[0-9a-f]{4}$ \
            && "$busid" =~ ^[0-9]+-[0-9]+(\.[0-9]+)*$ ]] || continue
          [[ "$whitelist" == *" $vp "* ]] || continue
          d="''${vp/:/-}-$ev"
          if [ -z "''${pids[$d]:-}" ] || ! kill -0 "''${pids[$d]}" 2>/dev/null; then
            echo "forwarding $d (busid $busid)"
            printf 'input %s\n' "$ev" | ${rpc} usb sys-usb | ${usbRecv}/bin/xen-input-recv "$d" &
            pids[$d]=$!
          fi
        done <<<"$inputs"
      fi
      sleep 3
    done
  '';

  service = description: script: {
    inherit description;
    wantedBy = [ "multi-user.target" ];
    # the rpc relay, as for nox-rpc's other users
    after = [ "nox-relay.service" ];
    serviceConfig = {
      ExecStart = script;
      User = "user";
      SupplementaryGroups = [ "uinput" ];
      Restart = "always";
      RestartSec = 5;
    };
  };
in
{
  config = lib.mkIf (vmRegistry.guiDomain == "sys-gui-gpu") {
    hardware.uinput.enable = true;
    systemd.services = {
      nox-gui-input = service "dom0's keyboard, touchpad and hotkeys as uinput devices" builtin;
      nox-gui-usb-input = service "USB input devices of sys-usb as uinput devices" usbInput;
    };
  };
}
