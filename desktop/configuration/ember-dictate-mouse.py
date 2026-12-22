#!/usr/bin/env python3
"""Push-to-talk for ember-dictate on both mouse side buttons (BTN_SIDE + BTN_EXTRA).

Grabs physical pointer devices that expose side buttons, forwards everything
except BTN_SIDE/BTN_EXTRA to one persistent uinput virtual mouse, and tracks
aggregate side-button state across all grabbed mice:

  * both side buttons held  -> ember-dictate start (runs as the desktop user)
  * either button released  -> ember-dictate stop

Swallowing BTN_SIDE/BTN_EXTRA prevents Back/Forward navigation and clicks in
the focused app while the chord is held. Run --self-test for pure-userspace
state-machine tests (no uinput, no evdev grabs, no ember-dictate calls).
"""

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
    """Pure event/chord state machine; uinput and command spawning are injected."""

    def __init__(self, run_action, emit_bytes, logger=log):
        self.run_action = run_action
        self.emit_bytes = emit_bytes
        self.log = logger
        self.devices = {}
        self.chord_active = False

    def add_device_fd(self, fd, name="", rdev=0):
        self.devices[fd] = _DeviceState(fd, name, rdev)

    def remove_device_fd(self, fd):
        if self.devices.pop(fd, None) is None:
            return
        # A chord cannot outlive the physical buttons that formed it.
        self._update_chord()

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

    def _handle_event(self, dev, etype, code, value, raw):
        if etype == EV_KEY and code in SIDE_BUTTONS:
            dev.frame_has_swallowed = True
            if value == 1:
                dev.held.add(code)
            elif value == 0:
                dev.held.discard(code)
            # value == 2 (autorepeat) is swallowed without changing state.
            return
        if etype == EV_MSC and dev.frame_has_swallowed:
            return
        dev.out_chunks.append(raw)
        if etype == EV_SYN and code == SYN_REPORT:
            if dev.out_chunks:
                self.emit_bytes(b"".join(dev.out_chunks))
                dev.out_chunks = []
            dev.frame_has_swallowed = False
            self._update_chord()

    def _update_chord(self):
        side_held = any(BTN_SIDE in d.held for d in self.devices.values())
        extra_held = any(BTN_EXTRA in d.held for d in self.devices.values())
        want = side_held and extra_held
        if want and not self.chord_active:
            self.chord_active = True
            self.log("both side buttons held -> ember-dictate start")
            self.run_action("start", False)
        elif not want and self.chord_active:
            self.chord_active = False
            self.log("side-button chord released -> ember-dictate stop")
            self.run_action("stop", False)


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
        # BTN_MISC (0x100) .. BTN_TASK (0x117), excluding BTN_SIDE/BTN_EXTRA so
        # the compositor's virtual pointer cannot even advertise side buttons.
        for key in range(0x100, 0x118):
            if key not in SIDE_BUTTONS:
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
    scan_interval = 1.0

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

    def scan_devices():
        for path in sorted(glob.glob("/dev/input/event*")):
            fd = None
            try:
                fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
                st = os.fstat(fd)
                if st.st_rdev in open_rdevs:
                    os.close(fd)
                    continue
                ok, name = is_candidate_mouse(fd)
                if not ok:
                    os.close(fd)
                    continue
                fcntl.ioctl(fd, EVIOCGRAB, 1)
                selector.register(fd, selectors.EVENT_READ, fd)
                open_rdevs.add(st.st_rdev)
                open_names[fd] = path
                daemon.add_device_fd(fd, name, st.st_rdev)
                log(f"grabbed {path} ({name})")
                fd = None  # ownership transferred to the selector/daemon
            except OSError as exc:
                log(f"skipping {path}: {exc.strerror or exc}")
            finally:
                if fd is not None:
                    try:
                        os.close(fd)
                    except OSError:
                        pass

    def on_signal(_signum, _frame):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    next_scan = 0.0
    try:
        scan_devices()
        next_scan = time.monotonic() + scan_interval
        while True:
            timeout = max(0.0, min(scan_interval, next_scan - time.monotonic()))
            events = selector.select(timeout)
            now = time.monotonic()
            if now >= next_scan:
                scan_devices()
                next_scan = now + scan_interval
            for key, _mask in events:
                fd = key.data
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
    finally:
        log("shutting down; cancelling active recording (if any) and releasing grabs")
        if daemon.chord_active:
            try:
                run_action("cancel", True)
            except Exception as exc:
                log(f"cancel on shutdown failed: {exc}")
        # Teardown must never fire fresh stop actions from state cleanup.
        daemon.run_action = lambda *_args: None
        daemon.chord_active = False
        for fd in list(open_names.keys()):
            drop_fd(fd)
        try:
            fcntl.ioctl(uinput_fd, UI_DEV_DESTROY)
        except OSError:
            pass
        os.close(uinput_fd)


def self_test():
    # Each test builds an isolated daemon with pipes standing in for evdev fds
    # and lists capturing uinput bytes and spawned ember-dictate actions.
    def harness():
        actions = []
        emitted = bytearray()
        daemon = SideButtonChordDaemon(
            run_action=lambda action, blocking: actions.append((action, blocking)),
            emit_bytes=lambda data: emitted.extend(data),
            logger=lambda _msg: None,
        )
        return daemon, actions, emitted

    def pipe_fd():
        rfd, wfd = os.pipe()
        os.set_blocking(rfd, False)
        os.set_blocking(wfd, False)
        return rfd, wfd

    def frame(*evs):
        return b"".join(make_event(t, c, v) for (t, c, v) in evs) + make_event(EV_SYN, SYN_REPORT, 0)

    SIDE_PRESS = (EV_KEY, BTN_SIDE, 1)
    SIDE_UP = (EV_KEY, BTN_SIDE, 0)
    EXTRA_PRESS = (EV_KEY, BTN_EXTRA, 1)
    EXTRA_UP = (EV_KEY, BTN_EXTRA, 0)

    # 1. Single side button alone never starts recording and is swallowed.
    d, actions, emitted = harness()
    r, w = pipe_fd()
    d.add_device_fd(r, "mouse-a")
    os.close(r)
    os.close(w)
    fake_fd = 1000
    d.add_device_fd(fake_fd, "mouse-a")
    d.feed_bytes(fake_fd, frame(SIDE_PRESS))
    d.feed_bytes(fake_fd, frame(SIDE_UP))
    assert actions == [], f"single side button triggered actions: {actions}"
    evs = parse_events(bytes(emitted))
    assert all(c not in SIDE_BUTTONS for (t, c, _v) in evs if t == EV_KEY), evs

    # 2. Ordinary buttons, motion and wheel pass through byte-for-byte.
    d, actions, emitted = harness()
    d.add_device_fd(fake_fd, "mouse-a")
    passthrough = (
        frame((EV_KEY, BTN_LEFT, 1), (EV_MSC, MSC_SCAN, 0x90001))
        + frame((EV_REL, 0x00, 12), (EV_REL, 0x01, -4), (EV_REL, 0x08, 1), (EV_REL, 0x0B, 120), (EV_KEY, BTN_LEFT, 0))
        + frame((EV_KEY, BTN_RIGHT, 1), (EV_KEY, BTN_MIDDLE, 1))
    )
    d.feed_bytes(fake_fd, passthrough)
    assert bytes(emitted) == passthrough, "ordinary mouse events were altered"
    assert actions == []

    # 3. Chord press order (side then extra), repeat, first-release stop.
    d, actions, emitted = harness()
    d.add_device_fd(fake_fd, "mouse-a")
    d.feed_bytes(fake_fd, frame(SIDE_PRESS, (EV_REL, 0x00, 5)))
    assert actions == [], "must not start before both buttons are held"
    assert (EV_REL, 0x00, 5) in parse_events(bytes(emitted)), "motion dropped during pending chord"
    emitted.clear()
    d.feed_bytes(fake_fd, frame(EXTRA_PRESS, (EV_MSC, MSC_SCAN, 0x90005)))
    assert actions == [("start", False)], f"expected start once, got {actions}"
    evs = parse_events(bytes(emitted))
    assert all(c not in SIDE_BUTTONS for (t, c, _v) in evs if t == EV_KEY), f"side button leaked: {evs}"
    assert all(t != EV_MSC for (t, _c, _v) in evs), f"MSC_SCAN from swallowed button leaked: {evs}"
    # Repeat event while held must neither restart nor leak.
    emitted.clear()
    d.feed_bytes(fake_fd, frame((EV_KEY, BTN_SIDE, 2)))
    assert actions == [("start", False)]
    assert all(c not in SIDE_BUTTONS for (t, c, _v) in parse_events(bytes(emitted)) if t == EV_KEY)
    # Release one button -> stop immediately even though the other is still down.
    d.feed_bytes(fake_fd, frame(SIDE_UP))
    assert actions == [("start", False), ("stop", False)], f"first release did not stop: {actions}"
    # Remaining button's release must not stop again.
    d.feed_bytes(fake_fd, frame(EXTRA_UP))
    assert actions == [("start", False), ("stop", False)], f"second release double-stopped: {actions}"

    # 4. Reverse press order (extra then side) and extra released first.
    d, actions, emitted = harness()
    d.add_device_fd(fake_fd, "mouse-a")
    d.feed_bytes(fake_fd, frame(EXTRA_PRESS) + frame(SIDE_PRESS) + frame(EXTRA_UP) + frame(SIDE_UP))
    assert actions == [("start", False), ("stop", False)], f"reverse order failed: {actions}"

    # 5. Partial struct split across read() boundaries.
    d, actions, emitted = harness()
    d.add_device_fd(fake_fd, "mouse-a")
    raw_press = frame(SIDE_PRESS)
    d.feed_bytes(fake_fd, raw_press[:10])
    assert actions == []
    d.feed_bytes(fake_fd, raw_press[10:] + frame(EXTRA_PRESS))
    assert actions == [("start", False)], f"split read broke press handling: {actions}"
    d.feed_bytes(fake_fd, frame(EXTRA_UP))
    assert actions == [("start", False), ("stop", False)]

    # 6. Aggregate state across two grabbed interfaces on the same mouse:
    #    buttons split across nodes still form a chord, and node disconnect stops.
    d, actions, emitted = harness()
    d.add_device_fd(2001, "mouse-if0")
    d.add_device_fd(2002, "mouse-if1")
    d.feed_bytes(2001, frame(SIDE_PRESS))
    d.feed_bytes(2002, frame(EXTRA_PRESS))
    assert actions == [("start", False)], f"cross-device chord failed: {actions}"
    d.remove_device_fd(2001)
    assert actions == [("start", False), ("stop", False)], f"disconnect mid-chord did not stop: {actions}"
    d.remove_device_fd(2002)
    assert actions == [("start", False), ("stop", False)], "stale release after disconnect double-stopped"

    # Exercise the real action runner construction and subprocess spawning
    # (including root's user/group/extra_groups kwargs when run as root).
    import sys as _sys
    runner_children = []
    runner = make_action_runner(pwd.getpwuid(os.geteuid()).pw_name, _sys.executable, runner_children)
    res = runner("--version", True)
    assert res is not None and res.returncode == 0, f"blocking runner failed: {res}"

    print("self-test passed: chord press/release, passthrough, repeat, partial read, cross-device, disconnect and runner")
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
