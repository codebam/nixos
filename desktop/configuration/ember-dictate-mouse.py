#!/usr/bin/env python3
"""Push-to-talk for ember-dictate on both mouse side buttons (BTN_SIDE + BTN_EXTRA).

Grabs physical pointer devices that expose side buttons and forwards them
through one persistent uinput virtual mouse using chord-overload semantics:

  * single side button tap/click on its own -> forwarded as a normal click
    on release (browser Back for BTN_SIDE, Forward for BTN_EXTRA), so
    individual side buttons keep working;
  * both side buttons held together          -> PTT chord: ember-dictate start
    on chord formation, ember-dictate stop on the first release, and neither
    side button's click is delivered to apps (no Back/Forward navigation).

Run --self-test for pure-userspace state-machine tests (no uinput, no evdev
grabs, no ember-dictate calls).
"""
import ctypes
import errno
import fcntl
import glob
import os
import pwd
import selectors
import signal
import struct
import subprocess
import sys
import time

UINPUT_NAME = "ember-dictate side-button mouse"

EV_SYN = 0x00
SYN_REPORT = 0x00
SYN_DROPPED = 0x03
EV_KEY = 0x01
EV_REL = 0x02
EV_MSC = 0x04

MSC_SCAN = 0x04
REL_X = 0x00
REL_Y = 0x01

BTN_LEFT = 0x110
BTN_RIGHT = 0x111
BTN_MIDDLE = 0x112
BTN_SIDE = 0x113
BTN_EXTRA = 0x114
SIDE_BUTTONS = (BTN_SIDE, BTN_EXTRA)

BUS_VIRTUAL = 0x06
EVENT_FORMAT = "llHHi"
EVENT_SIZE = struct.calcsize(EVENT_FORMAT)  # 24 bytes on 64-bit Linux


def _ioc(direction, type_char, nr, size):
    return (direction << 30) | (ord(type_char) << 8) | nr | (size << 16)


EVIOCGRAB = _ioc(1, "E", 0x90, 4)
EVIOCGKEY = lambda length: _ioc(2, "E", 0x18, length)
EVIOCGID = _ioc(2, "E", 0x02, 8)
EVIOCGNAME = lambda length: _ioc(2, "E", 0x06, length)
EVIOCGBIT = lambda ev, length: _ioc(2, "E", 0x20 + ev, length)

UI_SET_EVBIT = _ioc(1, "U", 100, 4)
UI_SET_KEYBIT = _ioc(1, "U", 101, 4)
UI_SET_RELBIT = _ioc(1, "U", 102, 4)
UI_SET_MSCBIT = _ioc(1, "U", 104, 4)
UI_DEV_CREATE = (ord("U") << 8) | 1
UI_DEV_DESTROY = (ord("U") << 8) | 2


def log(msg):
    print(f"[ember-dictate-mouse] {msg}", flush=True)


IN_CREATE = 0x00000100
IN_MOVED_TO = 0x00000080
IN_Q_OVERFLOW = 0x00004000
_INOTIFY_HDR = struct.Struct("iIII")


def open_inotify_watch(directory="/dev/input"):
    libc = ctypes.CDLL(None, use_errno=True)
    libc.inotify_init1.restype = ctypes.c_int
    libc.inotify_init1.argtypes = [ctypes.c_int]
    libc.inotify_add_watch.restype = ctypes.c_int
    libc.inotify_add_watch.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32]
    fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
    if fd < 0:
        raise OSError(ctypes.get_errno(), "inotify_init1 failed")
    wd = libc.inotify_add_watch(fd, directory.encode(), IN_CREATE | IN_MOVED_TO)
    if wd < 0:
        os.close(fd)
        raise OSError(ctypes.get_errno(), f"inotify_add_watch({directory}) failed")
    return fd


def parse_event_node_names(data):
    """Extract newly created /dev/input/event<N> basenames from inotify bytes.

    Returns (names, overflowed) where overflowed is True on IN_Q_OVERFLOW.
    """
    names = []
    overflowed = False
    off = 0
    hdr_size = _INOTIFY_HDR.size
    while off + hdr_size <= len(data):
        _wd, mask, _cookie, length = _INOTIFY_HDR.unpack_from(data, off)
        end = off + hdr_size + length
        if end > len(data):
            break
        raw_name = data[off + hdr_size : end].split(b"\0")[0].decode(errors="replace")
        if mask & IN_Q_OVERFLOW:
            overflowed = True
        if (mask & (IN_CREATE | IN_MOVED_TO)) and raw_name.startswith("event") and raw_name[5:].isdigit():
            names.append(raw_name)
        off = end
    return sorted(set(names)), overflowed


def bitset(buf, bit):
    return (buf[bit // 8] >> (bit % 8)) % 2 == 1


def make_event(etype, code, value, sec=0, usec=0):
    return struct.pack(EVENT_FORMAT, sec, usec, etype, code, value)


def parse_events(data):
    out = []
    for off in range(0, len(data), EVENT_SIZE):
        _, _, etype, code, value = struct.unpack_from(EVENT_FORMAT, data, off)
        out.append((etype, code, value))
    return out


class _DeviceState:
    __slots__ = ("fd", "name", "rdev", "held", "pending", "out_chunks", "frame_has_swallowed")

    def __init__(self, fd, name="", rdev=0):
        self.fd = fd
        self.name = name
        self.rdev = rdev
        self.held = set()
        self.pending = bytearray()
        self.out_chunks = []
        self.frame_has_swallowed = False


class SideButtonChordDaemon:
    """Pure event/chord state machine; uinput and command spawning are injected.

    Overload model (no timers):
      - A side button pressed alone sits in `pending_tap` and is emitted as a
        complete press+release click when physically released, unless the
        other side button is pressed before release.
      - When both are physically held, PTT starts (`start`) and neither press
        is forwarded. First release fires `stop`; any side button still held
        stays in `suppressed_held` until physically released so lifting the
        second finger never emits a stray click.
    Invariants:
      * pending_tap, suppressed_held are disjoint;
      * a code is only in those sets while physically held on some device.
    """

    def __init__(self, run_action, emit_bytes, logger=log):
        self.run_action = run_action
        self.emit_bytes = emit_bytes
        self.log = logger
        self.devices = {}
        self.chord_active = False
        self.pending_tap = set()
        self.suppressed_held = set()

    def add_device_fd(self, fd, name="", rdev=0):
        self.devices[fd] = _DeviceState(fd, name, rdev)

    def remove_device_fd(self, fd):
        if self.devices.pop(fd, None) is None:
            return
        for code in SIDE_BUTTONS:
            if not self._phys_held(code):
                self.pending_tap.discard(code)
                self.suppressed_held.discard(code)
        if self.chord_active and not self._chord_physically_held():
            self._end_chord(stop=True, reason="device disconnected during chord")
        self._assert_invariants()

    def feed_bytes(self, fd, data):
        dev = self.devices.get(fd)
        if dev is None:
            return
        dev.pending.extend(data)
        complete = (len(dev.pending) // EVENT_SIZE) * EVENT_SIZE
        off = 0
        while off < complete:
            raw = bytes(dev.pending[off : off + EVENT_SIZE])
            _, _, etype, code, value = struct.unpack(EVENT_FORMAT, raw)
            off += EVENT_SIZE
            self._handle_event(dev, etype, code, value, raw)
        if off:
            del dev.pending[:off]

    def _read_held_side_buttons(self, fd):
        kb = bytearray(64)
        fcntl.ioctl(fd, EVIOCGKEY(64), kb, True)
        return {c for c in SIDE_BUTTONS if bitset(kb, c)}

    def _resync_after_dropped(self, dev):
        # Kernel overflowed the evdev ring: drop buffered partial output and
        # re-read true button state from the kernel instead of forwarding
        # SYN_DROPPED (which would confuse libinput on the virtual mouse).
        dev.out_chunks = []
        dev.frame_has_swallowed = False
        try:
            kernel_held = self._read_held_side_buttons(dev.fd)
        except OSError:
            kernel_held = set()
        for c in SIDE_BUTTONS:
            now_k = c in kernel_held
            was_dev = c in dev.held
            if now_k and not was_dev:
                was_agg = self._phys_held(c)
                dev.held.add(c)
                if not was_agg:
                    self._on_press_edge(dev, c)
            elif not now_k and was_dev:
                dev.held.discard(c)
                if not self._phys_held(c):
                    self._on_release_edge(dev, c)
        if dev.out_chunks:
            self.emit_bytes(b"".join(dev.out_chunks))
            dev.out_chunks = []
        self._assert_invariants()

    def _handle_event(self, dev, etype, code, value, raw):
        if etype == EV_SYN and code == SYN_DROPPED:
            self._resync_after_dropped(dev)
            return
        if etype == EV_KEY and code in SIDE_BUTTONS:
            if value == 1:
                was_held = self._phys_held(code)
                dev.held.add(code)
                dev.frame_has_swallowed = True
                if not was_held:
                    self._on_press_edge(dev, code)
            elif value == 0:
                dev.held.discard(code)
                dev.frame_has_swallowed = True
                if not self._phys_held(code):
                    self._on_release_edge(dev, code)
            else:
                dev.frame_has_swallowed = True
            self._flush_frame_if_syn(dev, etype, code)
            self._assert_invariants()
            return
        if etype == EV_MSC and dev.frame_has_swallowed:
            self._flush_frame_if_syn(dev, etype, code)
            return
        dev.out_chunks.append(raw)
        self._flush_frame_if_syn(dev, etype, code)

    def _flush_frame_if_syn(self, dev, etype, code):
        if etype == EV_SYN and code == SYN_REPORT:
            if dev.out_chunks:
                self.emit_bytes(b"".join(dev.out_chunks))
                dev.out_chunks = []
            dev.frame_has_swallowed = False

    def _phys_held(self, code):
        return any(code in d.held for d in self.devices.values())

    def _chord_physically_held(self):
        return self._phys_held(BTN_SIDE) and self._phys_held(BTN_EXTRA)

    def _queue_click(self, dev, code):
        dev.out_chunks.append(make_event(EV_KEY, code, 1))
        dev.out_chunks.append(make_event(EV_SYN, SYN_REPORT, 0))
        dev.out_chunks.append(make_event(EV_KEY, code, 0))
        dev.out_chunks.append(make_event(EV_SYN, SYN_REPORT, 0))

    def _on_press_edge(self, dev, code):
        other = BTN_EXTRA if code == BTN_SIDE else BTN_SIDE
        if self.chord_active:
            self.pending_tap.discard(code)
            self.suppressed_held.add(code)
            return
        if self._phys_held(other):
            # Other side button already held (pending or still down from a
            # previous chord): both are now held -> start push-to-talk.
            self.chord_active = True
            self.pending_tap.difference_update(SIDE_BUTTONS)
            for c in SIDE_BUTTONS:
                if self._phys_held(c):
                    self.suppressed_held.add(c)
            self.log("both side buttons held -> ember-dictate start")
            self.run_action("start", False)
        else:
            # Alone so far: hold back until release or chord formation.
            self.suppressed_held.discard(code)
            self.pending_tap.add(code)

    def _on_release_edge(self, dev, code):
        if self.chord_active:
            # Chord ends on the first button release.
            self.pending_tap.discard(code)
            self.suppressed_held.discard(code)
            self._end_chord(stop=True, reason="side-button chord released")
        elif code in self.pending_tap:
            self.pending_tap.discard(code)
            # Single side button used alone -> deliver its normal click.
            self._queue_click(dev, code)
        else:
            self.suppressed_held.discard(code)

    def _end_chord(self, stop, reason):
        self.chord_active = False
        # Keep any still-held side button suppressed until it comes up so its
        # eventual release cannot trigger a stray Back/Forward click.
        for c in SIDE_BUTTONS:
            self.pending_tap.discard(c)
            if self._phys_held(c):
                self.suppressed_held.add(c)
            else:
                self.suppressed_held.discard(c)
        self.log(f"{reason} -> ember-dictate stop")
        if stop:
            self.run_action("stop", False)

    def _assert_invariants(self):
        assert not (self.pending_tap and self.suppressed_held), (
            f"pending_tap and suppressed_held overlap: {self.pending_tap} {self.suppressed_held}"
        )
        for c in self.pending_tap | self.suppressed_held:
            assert self._phys_held(c), f"button {c:#x} tracked as held but not physical"


def is_candidate_mouse(fd):
    try:
        name_buf = bytearray(256)
        fcntl.ioctl(fd, EVIOCGNAME(256), name_buf, True)
        name = bytes(name_buf).split(b"\0")[0].decode(errors="replace")
        if name == UINPUT_NAME:
            return False, name

        id_buf = bytearray(8)
        fcntl.ioctl(fd, EVIOCGID, id_buf, True)
        bustype = struct.unpack("HHHH", bytes(id_buf))[0]
        if bustype == BUS_VIRTUAL:
            return False, name

        ev_buf = bytearray(8)
        fcntl.ioctl(fd, EVIOCGBIT(0, 8), ev_buf, True)
        if not (bitset(ev_buf, EV_KEY) and bitset(ev_buf, EV_REL)):
            return False, name

        rel_buf = bytearray(4)
        fcntl.ioctl(fd, EVIOCGBIT(EV_REL, 4), rel_buf, True)
        if not (bitset(rel_buf, REL_X) and bitset(rel_buf, REL_Y)):
            return False, name

        key_buf = bytearray(64)
        fcntl.ioctl(fd, EVIOCGBIT(EV_KEY, 64), key_buf, True)
        if not (bitset(key_buf, BTN_SIDE) and bitset(key_buf, BTN_EXTRA)):
            return False, name
        return True, name
    except OSError:
        return False, ""


def create_uinput_mouse(retries=60, retry_sleep=1.0):
    for attempt in range(retries):
        try:
            fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK | os.O_CLOEXEC)
            break
        except OSError as exc:
            if exc.errno not in (errno.ENOENT, errno.ENODEV, errno.EACCES) or attempt == retries - 1:
                raise
            time.sleep(retry_sleep)
    try:
        for ev in (EV_SYN, EV_KEY, EV_REL, EV_MSC):
            fcntl.ioctl(fd, UI_SET_EVBIT, ev)
        # BTN_MISC (0x100) .. BTN_TASK (0x117), including BTN_SIDE/BTN_EXTRA:
        # single side buttons are forwarded as normal clicks on release.
        for key in range(0x100, 0x118):
            fcntl.ioctl(fd, UI_SET_KEYBIT, key)
        # REL_X .. REL_HWHEEL_HI_RES (0x00 .. 0x0c), including high-res wheel.
        for rel in range(0x00, 0x0D):
            fcntl.ioctl(fd, UI_SET_RELBIT, rel)
        fcntl.ioctl(fd, UI_SET_MSCBIT, MSC_SCAN)

        udev = bytearray(1116)  # struct uinput_user_dev on Linux
        name_bytes = UINPUT_NAME.encode("utf-8")
        udev[0 : len(name_bytes)] = name_bytes
        struct.pack_into("HHHHI", udev, 80, BUS_VIRTUAL, 0x2333, 0x6667, 1, 0)
        written = os.write(fd, bytes(udev))
        if written != len(udev):
            raise OSError(f"short write to uinput_user_dev: {written}/{len(udev)}")
        fcntl.ioctl(fd, UI_DEV_CREATE)
        # Give udev and the compositor's libinput backend a moment to add the
        # virtual pointer before any physical device forwards motion/clicks.
        time.sleep(1.0)
        return fd
    except Exception:
        os.close(fd)
        raise


def write_all(fd, data):
    view = memoryview(data)
    while view:
        try:
            n = os.write(fd, view)
            view = view[n:]
        except BlockingIOError:
            time.sleep(0.001)


def wayland_display_for(uid):
    runtime = f"/run/user/{uid}"
    for candidate in ("wayland-1", "wayland-0"):
        if os.path.exists(os.path.join(runtime, candidate)):
            return candidate
    sockets = sorted(
        os.path.basename(p)
        for p in glob.glob(os.path.join(runtime, "wayland-*"))
        if not p.endswith(".lock")
    )
    return sockets[0] if sockets else "wayland-1"


def make_action_runner(user_name, ember_bin, children):
    pw = pwd.getpwnam(user_name)
    # os.getgrouplist() returns integer gids directly.
    gids = list(os.getgrouplist(pw.pw_name, pw.pw_gid))
    drop_priv = os.geteuid() == 0

    def child_env():
        return {
            "HOME": pw.pw_dir,
            "USER": pw.pw_name,
            "LOGNAME": pw.pw_name,
            "PATH": "/run/current-system/sw/bin:/run/wrappers/bin",
            "XDG_RUNTIME_DIR": f"/run/user/{pw.pw_uid}",
            "WAYLAND_DISPLAY": wayland_display_for(pw.pw_uid),
            "DBUS_SESSION_BUS_ADDRESS": f"unix:path=/run/user/{pw.pw_uid}/bus",
            "XDG_SESSION_TYPE": "wayland",
        }

    def run_action(action, blocking):
        argv = [ember_bin, action]
        kwargs = {}
        if drop_priv:
            kwargs.update(user=pw.pw_uid, group=pw.pw_gid, extra_groups=gids)
        if blocking:
            return subprocess.run(
                argv,
                env=child_env(),
                stdin=subprocess.DEVNULL,
                close_fds=True,
                timeout=15,
                check=False,
                **kwargs,
            )
        proc = subprocess.Popen(
            argv,
            env=child_env(),
            stdin=subprocess.DEVNULL,
            start_new_session=True,
            close_fds=True,
            **kwargs,
        )
        children.append(proc)
        return None

    return run_action


def run_daemon(user_name, ember_bin):
    children = []
    run_action = make_action_runner(user_name, ember_bin, children)

    uinput_fd = create_uinput_mouse()
    daemon = SideButtonChordDaemon(
        run_action=run_action,
        emit_bytes=lambda data: write_all(uinput_fd, data),
    )

    selector = selectors.DefaultSelector()
    open_rdevs = set()
    open_names = {}  # fd -> path for logging

    def drop_fd(fd):
        try:
            selector.unregister(fd)
        except (KeyError, ValueError):
            pass
        daemon.remove_device_fd(fd)
        try:
            open_rdevs.discard(os.fstat(fd).st_rdev)
        except OSError:
            pass
        try:
            fcntl.ioctl(fd, EVIOCGRAB, 0)
        except OSError:
            pass
        try:
            os.close(fd)
        except OSError:
            pass
        open_names.pop(fd, None)

    def try_open_candidate(path):
        # Never block the loop on ungrabbable devices beyond a single open.
        try:
            st = os.stat(path)
        except OSError:
            return False
        if st.st_rdev in open_rdevs:
            return False
        fd = None
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC | os.O_NOFOLLOW)
            st = os.fstat(fd)
            if st.st_rdev in open_rdevs:
                os.close(fd)
                return False
            ok, name = is_candidate_mouse(fd)
            if not ok:
                os.close(fd)
                return False
            fcntl.ioctl(fd, EVIOCGRAB, 1)
            selector.register(fd, selectors.EVENT_READ, ("dev", fd))
            open_rdevs.add(st.st_rdev)
            open_names[fd] = path
            daemon.add_device_fd(fd, name, st.st_rdev)
            log(f"grabbed {path} ({name})")
            fd = None  # ownership transferred to selector/daemon
            return True
        except OSError as exc:
            log(f"skipping {path}: {exc.strerror or exc}")
            return False
        finally:
            if fd is not None:
                try:
                    os.close(fd)
                except OSError:
                    pass

    def scan_all_once():
        for path in sorted(glob.glob("/dev/input/event*")):
            try_open_candidate(path)

    def on_signal(_signum, _frame):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    inotify_fd = None
    try:
        # Full probe runs ONCE before entering the forwarding loop. After
        # that, hotplug is driven by inotify on /dev/input, so probing never
        # blocks event delivery on a timer.
        scan_all_once()
        try:
            inotify_fd = open_inotify_watch("/dev/input")
            selector.register(inotify_fd, selectors.EVENT_READ, ("inotify", inotify_fd))
        except OSError as exc:
            log(f"WARNING: inotify unavailable ({exc}); hotplug limited to already-open devices")

        while True:
            # No periodic device scanning here: wake promptly only when a
            # child needs reaping, otherwise sleep until evdev/inotify events.
            timeout = 0.2 if children else 5.0
            events = selector.select(timeout)
            iter_start = time.monotonic()
            for key, _mask in events:
                kind, fd = key.data
                if kind == "inotify":
                    pending_bytes = b""
                    while True:
                        try:
                            chunk = os.read(fd, 65536)
                        except BlockingIOError:
                            break
                        except InterruptedError:
                            continue
                        except OSError:
                            break
                        if not chunk:
                            break
                        pending_bytes += chunk
                    new_names, overflowed = parse_event_node_names(pending_bytes)
                    for name in new_names:
                        try_open_candidate(f"/dev/input/{name}")
                    if overflowed:
                        scan_all_once()
                    continue

                disconnected = False
                while True:
                    try:
                        data = os.read(fd, 65536)
                    except BlockingIOError:
                        break
                    except InterruptedError:
                        continue
                    except OSError as exc:
                        log(f"read failed on {open_names.get(fd, fd)} ({exc.strerror}); dropping device")
                        disconnected = True
                        break
                    if not data:
                        log(f"device disconnected: {open_names.get(fd, fd)}")
                        disconnected = True
                        break
                    daemon.feed_bytes(fd, data)
                if disconnected:
                    drop_fd(fd)
            children[:] = [p for p in children if p.poll() is None]
            iter_ms = (time.monotonic() - iter_start) * 1000.0
            if iter_ms > 50.0:
                log(f"WARNING: input loop iteration took {iter_ms:.1f}ms")
    finally:
        log("shutting down; cancelling active recording (if any) and releasing grabs")
        if daemon.chord_active:
            try:
                run_action("cancel", True)
            except Exception as exc:
                log(f"cancel on shutdown failed: {exc}")
        daemon.run_action = lambda *_args: None
        daemon.chord_active = False
        for fd in list(open_names.keys()):
            drop_fd(fd)
        if inotify_fd is not None:
            try:
                os.close(inotify_fd)
            except OSError:
                pass
        try:
            fcntl.ioctl(uinput_fd, UI_DEV_DESTROY)
        except OSError:
            pass
        os.close(uinput_fd)


def self_test():
    def harness():
        actions = []
        emitted = bytearray()
        daemon = SideButtonChordDaemon(
            run_action=lambda action, blocking: actions.append((action, blocking)),
            emit_bytes=lambda data: emitted.extend(data),
            logger=lambda _msg: None,
        )
        return daemon, actions, emitted

    def frame(*evs):
        return b"".join(make_event(t, c, v) for (t, c, v) in evs) + make_event(EV_SYN, SYN_REPORT, 0)

    def key_events(buf):
        return [(c, v) for (t, c, v) in parse_events(bytes(buf)) if t == EV_KEY]

    SIDE_PRESS = (EV_KEY, BTN_SIDE, 1)
    SIDE_UP = (EV_KEY, BTN_SIDE, 0)
    EXTRA_PRESS = (EV_KEY, BTN_EXTRA, 1)
    EXTRA_UP = (EV_KEY, BTN_EXTRA, 0)
    fd = 1000

    # 1. Individual side-button taps still work and never start PTT.
    for code, press, up in ((BTN_SIDE, SIDE_PRESS, SIDE_UP), (BTN_EXTRA, EXTRA_PRESS, EXTRA_UP)):
        d, actions, emitted = harness()
        d.add_device_fd(fd, "mouse-a")
        d.feed_bytes(fd, frame(press))
        assert emitted == b"".join([]) or key_events(emitted) == [], f"{code:#x} press should be buffered"
        d.feed_bytes(fd, frame(up))
        assert key_events(emitted) == [(code, 1), (code, 0)], f"single-button click missing: {key_events(emitted)}"
        assert actions == [], f"single-button click started PTT: {actions}"

    # Repeated single clicks alternate Back/Forward cleanly.
    d, actions, emitted = harness()
    d.add_device_fd(fd, "mouse-a")
    for press, up, code in ((SIDE_PRESS, SIDE_UP, BTN_SIDE), (EXTRA_PRESS, EXTRA_UP, BTN_EXTRA), (SIDE_PRESS, SIDE_UP, BTN_SIDE)):
        d.feed_bytes(fd, frame(press) + frame(up))
    assert key_events(emitted) == [(BTN_SIDE, 1), (BTN_SIDE, 0), (BTN_EXTRA, 1), (BTN_EXTRA, 0), (BTN_SIDE, 1), (BTN_SIDE, 0)]
    assert actions == []

    # 2. Ordinary buttons, motion and wheel pass through byte-for-byte, including while a side button is pending.
    d, actions, emitted = harness()
    d.add_device_fd(fd, "mouse-a")
    passthrough = (
        frame((EV_KEY, BTN_LEFT, 1), (EV_MSC, MSC_SCAN, 0x90001))
        + frame((EV_REL, 0x00, 12), (EV_REL, 0x01, -4), (EV_REL, 0x08, 1), (EV_REL, 0x0B, 120), (EV_KEY, BTN_LEFT, 0))
        + frame((EV_KEY, BTN_RIGHT, 1), (EV_KEY, BTN_MIDDLE, 1))
    )
    d.feed_bytes(fd, passthrough)
    assert bytes(emitted) == passthrough
    emitted.clear()
    d.feed_bytes(fd, frame(SIDE_PRESS) + passthrough + frame(SIDE_UP))
    got_keys = key_events(emitted)
    assert got_keys[-2:] == [(BTN_SIDE, 1), (BTN_SIDE, 0)], f"pending release click wrong: {got_keys}"
    assert (EV_REL, 0x00, 12) in parse_events(bytes(emitted)), "motion dropped during pending side button"

    # 3. Chord: side then extra -> start on both held, no side clicks leak, stop on first release, second release silent.
    d, actions, emitted = harness()
    d.add_device_fd(fd, "mouse-a")
    d.feed_bytes(fd, frame(SIDE_PRESS) + frame(EXTRA_PRESS, (EV_MSC, MSC_SCAN, 0x90005)))
    assert actions == [("start", False)], f"chord did not start: {actions}"
    assert key_events(emitted) == [], f"chord leaked side clicks: {key_events(emitted)}"
    d.feed_bytes(fd, frame((EV_KEY, BTN_SIDE, 2)))
    assert actions == [("start", False)], f"repeat restarted chord: {actions}"
    d.feed_bytes(fd, frame(SIDE_UP))
    assert actions == [("start", False), ("stop", False)], f"first release did not stop: {actions}"
    d.feed_bytes(fd, frame(EXTRA_UP))
    assert actions == [("start", False), ("stop", False)], f"second release double-stopped: {actions}"
    assert key_events(emitted) == [], f"chord leaked Back/Forward click: {key_events(emitted)}"

    # After chord, individual side buttons immediately work again.
    emitted.clear()
    d.feed_bytes(fd, frame(EXTRA_PRESS) + frame(EXTRA_UP))
    assert key_events(emitted) == [(BTN_EXTRA, 1), (BTN_EXTRA, 0)], f"tap after chord broken: {key_events(emitted)}"
    assert actions == [("start", False), ("stop", False)]

    # 4. Reverse order (extra then side), extra released first.
    d, actions, emitted = harness()
    d.add_device_fd(fd, "mouse-a")
    d.feed_bytes(fd, frame(EXTRA_PRESS) + frame(SIDE_PRESS) + frame(EXTRA_UP) + frame(SIDE_UP))
    assert actions == [("start", False), ("stop", False)], f"reverse chord failed: {actions}"
    assert key_events(emitted) == [], f"reverse chord leaked clicks: {key_events(emitted)}"

    # 5. Re-press before lifting leftover finger starts another recording cleanly.
    d, actions, emitted = harness()
    d.add_device_fd(fd, "mouse-a")
    d.feed_bytes(fd, frame(SIDE_PRESS) + frame(EXTRA_PRESS))   # chord 1 -> start
    d.feed_bytes(fd, frame(SIDE_UP))                            # first release -> stop, EXTRA still held
    d.feed_bytes(fd, frame(SIDE_PRESS))                         # press SIDE again while EXTRA still down
    assert actions == [("start", False), ("stop", False), ("start", False)], f"re-press did not re-chord: {actions}"
    d.feed_bytes(fd, frame(EXTRA_UP) + frame(SIDE_UP))          # release both -> one stop, no clicks
    assert actions == [("start", False), ("stop", False), ("start", False), ("stop", False)], f"bad stop count: {actions}"
    assert key_events(emitted) == [], f"re-press sequence leaked clicks: {key_events(emitted)}"

    # 6. Partial struct split across read() boundaries.
    d, actions, emitted = harness()
    d.add_device_fd(fd, "mouse-a")
    raw_press = frame(SIDE_PRESS)
    d.feed_bytes(fd, raw_press[:10])
    d.feed_bytes(fd, raw_press[10:])
    assert actions == [] and key_events(emitted) == []
    d.feed_bytes(fd, frame(SIDE_UP))
    assert key_events(emitted) == [(BTN_SIDE, 1), (BTN_SIDE, 0)] and actions == []

    # 7. Cross-device tracking: same physical button mirrored on two nodes produces only ONE click;
    #    buttons split across nodes form a chord; disconnect mid-chord stops.
    d, actions, emitted = harness()
    d.add_device_fd(2001, "mouse-if0")
    d.add_device_fd(2002, "mouse-if1")
    d.feed_bytes(2001, frame(SIDE_PRESS))
    d.feed_bytes(2002, frame(SIDE_PRESS))
    d.feed_bytes(2001, frame(SIDE_UP))
    assert key_events(emitted) == [], "button released on only one node must stay held"
    d.feed_bytes(2002, frame(SIDE_UP))
    assert key_events(emitted) == [(BTN_SIDE, 1), (BTN_SIDE, 0)], f"mirrored click count wrong: {key_events(emitted)}"
    emitted.clear()
    d.feed_bytes(2001, frame(SIDE_PRESS))
    d.feed_bytes(2002, frame(EXTRA_PRESS))
    assert actions == [("start", False)], f"cross-device chord failed: {actions}"
    d.remove_device_fd(2001)  # SIDE disappears while EXTRA still held -> stop, EXTRA suppressed
    assert actions == [("start", False), ("stop", False)], f"disconnect mid-chord did not stop: {actions}"
    d.feed_bytes(2002, frame(EXTRA_UP))
    assert actions == [("start", False), ("stop", False)] and key_events(emitted) == []

    # 8. Disconnect while a single button is pending does not emit a click.
    d, actions, emitted = harness()
    d.add_device_fd(3001, "mouse-x")
    d.feed_bytes(3001, frame(SIDE_PRESS))
    d.remove_device_fd(3001)
    assert actions == [] and key_events(emitted) == []

    # 9. Inotify parser filters only /dev/input/event<N> names and flags overflow.
    def ino(mask, name):
        raw = name.encode() + b"\0"
        pad = (4 - (len(raw) % 4)) % 4
        body = raw + b"\0" * pad
        return struct.pack("iIII", 1, mask, 0, len(body)) + body
    blob = ino(IN_CREATE, "event7") + ino(IN_CREATE, "mouse0") + ino(IN_MOVED_TO, "event12") + ino(IN_CREATE, "by-id") + ino(IN_CREATE, "eventx")
    names, ovf = parse_event_node_names(blob)
    assert names == ["event12", "event7"] and ovf is False, f"inotify parse wrong: {names} {ovf}"
    names, ovf = parse_event_node_names(ino(IN_Q_OVERFLOW, ""))
    assert names == [] and ovf is True

    # 10. SYN_DROPPED resyncs from kernel state and never forwards SYN_DROPPED.
    d, actions, emitted = harness()
    d.add_device_fd(fd, "mouse-a")
    d.feed_bytes(fd, frame(SIDE_PRESS) + frame(EXTRA_PRESS))  # chord active
    assert actions == [("start", False)]
    # Simulate overflow while kernel says BTN_SIDE is still held and EXTRA released:
    d._read_held_side_buttons = lambda _fd: {BTN_SIDE}
    emitted.clear()
    d.feed_bytes(fd, frame((EV_SYN, SYN_DROPPED, 0)) + frame((EV_REL, 0x00, 3)))
    assert actions == [("start", False), ("stop", False)], f"SYN_DROPPED did not sync release: {actions}"
    assert all(t != EV_SYN or c != SYN_DROPPED for (t, c, _v) in parse_events(bytes(emitted))), "SYN_DROPPED forwarded"
    assert (EV_REL, 0x00, 3) in parse_events(bytes(emitted)), "motion after SYN_DROPPED lost"
    # Extra's release after resync must stay silent (no stray click), SIDE single press sync must not duplicate.
    d._read_held_side_buttons = lambda _fd: {BTN_SIDE}
    emitted.clear()
    d.feed_bytes(fd, frame((EV_SYN, SYN_DROPPED, 0)))
    assert key_events(emitted) == [] and actions == [("start", False), ("stop", False)]

    # 11. Real action runner construction + spawning (incl. root's privilege drop).
    import sys as _sys
    runner_children = []
    runner = make_action_runner(pwd.getpwuid(os.geteuid()).pw_name, _sys.executable, runner_children)
    res = runner("--version", True)
    assert res is not None and res.returncode == 0, f"blocking runner failed: {res}"

    print("self-test passed: individual taps, chord PTT, inotify parse, SYN_DROPPED resync, cross-device, disconnect, runner")
    return 0


def main():
    if "--self-test" in sys.argv:
        return self_test()
    user_name = "codebam"
    ember_bin = "ember-dictate"
    args = sys.argv[1:]
    i = 0
    while i < len(args):
        if args[i] == "--user" and i + 1 < len(args):
            user_name = args[i + 1]
            i += 2
        elif args[i] == "--ember-dictate" and i + 1 < len(args):
            ember_bin = args[i + 1]
            i += 2
        else:
            print(f"unknown argument: {args[i]}", file=sys.stderr)
            return 2
    log(f"starting (desktop user={user_name}, ember-dictate={ember_bin})")
    run_daemon(user_name, ember_bin)
    return 0


if __name__ == "__main__":
    sys.exit(main())
