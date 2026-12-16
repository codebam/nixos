#!/usr/bin/env python3
"""Bidirectional HID Telephony <-> PipeWire mute sync for the Shure MV6 (14ed:1026).

Why HID Telephony instead of UAC2 polling:
- Writing Report ID 5 (Off-Hook = 1) switches the MV6 into Telephony sync mode,
  where Report ID 6 (Mute LED = 0/1) drives both the red mute LED and the
  internal mute switch with no echo input report.
- Tapping the capacitive button emits Report ID 4 with bit 1 set (Phone Mute
  relative toggle pulse), so both directions stay event-driven with zero polling.
"""

from __future__ import annotations

import glob
import json
import os
import select
import signal
import subprocess
import sys
import time

HID_ID_MATCH = "HID_ID=0003:000014ED:00001026"
ALSA_COMPONENTS = "USB14ed:1026"
MV6_NODE_PREFIX = "alsa_input.usb-Shure_Inc_Shure_MV6_"

REPORT_TELEPHONY_IN = 0x04
BIT_PHONE_MUTE = 0x02
REPORT_OFF_HOOK = 0x05
REPORT_MUTE_LED = 0x06

running = True


def log(msg: str) -> None:
    print(f"shure-mv6-mute-sync: {msg}", file=sys.stderr, flush=True)


def find_mv6_hidraw() -> str | None:
    for path in sorted(glob.glob("/sys/class/hidraw/hidraw*")):
        uevent_path = os.path.join(path, "device", "uevent")
        try:
            with open(uevent_path, "r", encoding="utf-8", errors="ignore") as f:
                content = f.read()
        except OSError:
            continue
        for line in content.splitlines():
            if line.strip().upper() == HID_ID_MATCH:
                return os.path.join("/dev", os.path.basename(path))
    return None


def is_mv6_source(obj: dict) -> bool:
    if obj.get("type") != "PipeWire:Interface:Node":
        return False
    info = obj.get("info") or {}
    props = info.get("props") or {}
    if props.get("media.class") != "Audio/Source":
        return False
    if props.get("alsa.components") == ALSA_COMPONENTS:
        return True
    name = props.get("node.name") or ""
    return name.startswith(MV6_NODE_PREFIX)


def extract_mute(obj: dict) -> bool | None:
    info = obj.get("info") or {}
    params = info.get("params") or {}
    for entry in params.get("Props") or []:
        if isinstance(entry, dict) and "mute" in entry:
            return bool(entry["mute"])
    return None


class SyncDaemon:
    def __init__(self) -> None:
        self.hid_fd: int | None = None
        self.hid_path: str | None = None
        self.mv6_node_id: int | None = None
        self.pw_muted: bool | None = None
        self.synced_hid_mute: bool | None = None
        self.retry_hid_at: float | None = None
        self.last_open_err: str | None = None

    def open_hid(self) -> bool:
        if self.hid_fd is not None:
            return True
        path = find_mv6_hidraw()
        if path is None:
            return False
        try:
            fd = os.open(path, os.O_RDWR | os.O_NONBLOCK)
        except OSError as exc:
            err = f"cannot open {path}: {exc}"
            if err != self.last_open_err:
                log(err)
                self.last_open_err = err
            return False

        # Drain any stale input reports queued before we opened the handle.
        while True:
            try:
                if not os.read(fd, 128):
                    break
            except BlockingIOError:
                break
            except OSError:
                os.close(fd)
                return False

        try:
            os.write(fd, bytes([REPORT_OFF_HOOK, 1]))
        except OSError as exc:
            log(f"failed to assert Off-Hook on {path}: {exc}")
            os.close(fd)
            return False

        self.hid_fd = fd
        self.hid_path = path
        self.synced_hid_mute = None
        self.retry_hid_at = None
        self.last_open_err = None
        log(f"attached {path} (Off-Hook=1)")
        if self.pw_muted is not None:
            self.sync_hid_mute(self.pw_muted)
        return True

    def close_hid(self, *, release_off_hook: bool) -> None:
        if self.hid_fd is None:
            return
        fd = self.hid_fd
        path = self.hid_path
        self.hid_fd = None
        self.hid_path = None
        self.synced_hid_mute = None
        if release_off_hook:
            try:
                os.write(fd, bytes([REPORT_OFF_HOOK, 0]))
            except OSError:
                pass
        try:
            os.close(fd)
        except OSError:
            pass
        log(f"detached {path}")

    def sync_hid_mute(self, muted: bool) -> None:
        if self.hid_fd is None:
            return
        if self.synced_hid_mute == muted:
            return
        try:
            # Re-assert Off-Hook before Mute LED so suspend/resume recovers cleanly.
            os.write(self.hid_fd, bytes([REPORT_OFF_HOOK, 1]))
            os.write(self.hid_fd, bytes([REPORT_MUTE_LED, 1 if muted else 0]))
            self.synced_hid_mute = muted
        except OSError as exc:
            log(f"hid write failed ({exc}); detaching")
            self.close_hid(release_off_hook=False)
            if self.mv6_node_id is not None:
                self.retry_hid_at = time.monotonic() + 1.0

    def handle_hid_readable(self) -> None:
        assert self.hid_fd is not None
        toggles = 0
        while True:
            try:
                pkt = os.read(self.hid_fd, 128)
            except BlockingIOError:
                break
            except OSError as exc:
                log(f"hid read failed ({exc}); detaching")
                self.close_hid(release_off_hook=False)
                if self.mv6_node_id is not None:
                    self.retry_hid_at = time.monotonic() + 1.0
                return
            if not pkt:
                self.close_hid(release_off_hook=False)
                return
            if len(pkt) >= 2 and pkt[0] == REPORT_TELEPHONY_IN and (pkt[1] & BIT_PHONE_MUTE):
                toggles += 1

        if toggles == 0:
            return
        if self.mv6_node_id is None:
            log("button tap ignored: MV6 PipeWire source not found yet")
            return

        target = bool(self.pw_muted)
        for _ in range(toggles):
            target = not target

        res = subprocess.run(
            ["wpctl", "set-mute", str(self.mv6_node_id), "1" if target else "0"],
            check=False,
            capture_output=True,
            text=True,
        )
        if res.returncode != 0:
            log(f"wpctl set-mute failed ({res.returncode}): {res.stderr.strip()}")
            return

        self.pw_muted = target
        self.synced_hid_mute = None
        self.sync_hid_mute(target)
        log(f"button tap -> PipeWire node {self.mv6_node_id} mute={target}")

    def handle_pw_objects(self, objs: list[dict]) -> None:
        for obj in objs:
            oid = obj.get("id")
            if obj.get("info") is None:
                if oid == self.mv6_node_id:
                    log(f"MV6 PipeWire node {oid} removed")
                    self.mv6_node_id = None
                    self.pw_muted = None
                    self.retry_hid_at = None
                continue

            if oid == self.mv6_node_id or is_mv6_source(obj):
                is_new = oid != self.mv6_node_id
                self.mv6_node_id = oid
                mute = extract_mute(obj)
                if mute is not None:
                    changed = mute != self.pw_muted
                    self.pw_muted = mute
                    if is_new:
                        log(f"bound MV6 PipeWire node {oid} (mute={mute})")
                    elif changed:
                        log(f"PipeWire node {oid} mute={mute} -> syncing LED")
                elif is_new:
                    log(f"bound MV6 PipeWire node {oid}")

                if self.hid_fd is None:
                    if not self.open_hid():
                        self.retry_hid_at = time.monotonic() + 1.0
                elif self.pw_muted is not None:
                    self.sync_hid_mute(self.pw_muted)

    def run_pw_session(self) -> None:
        proc = subprocess.Popen(
            ["pw-dump", "-m", "-N"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
        )
        assert proc.stdout is not None
        pw_fd = proc.stdout.fileno()
        raw_buf = bytearray()
        chunk_lines: list[bytes] = []

        try:
            while running:
                fds = [pw_fd]
                if self.hid_fd is not None:
                    fds.append(self.hid_fd)

                timeout: float | None = None
                if self.retry_hid_at is not None and self.hid_fd is None:
                    timeout = max(0.05, self.retry_hid_at - time.monotonic())

                try:
                    readable, _, _ = select.select(fds, [], [], timeout)
                except InterruptedError:
                    continue

                if self.hid_fd is not None and self.hid_fd in readable:
                    self.handle_hid_readable()

                if pw_fd in readable:
                    data = os.read(pw_fd, 65536)
                    if not data:
                        log("pw-dump exited; reconnecting")
                        break
                    raw_buf.extend(data)
                    while True:
                        nl = raw_buf.find(b"\n")
                        if nl == -1:
                            break
                        line = bytes(raw_buf[:nl])
                        del raw_buf[: nl + 1]
                        chunk_lines.append(line)
                        stripped = line.rstrip(b"\r")
                        if stripped in (b"]", b"[]"):
                            payload = b"\n".join(chunk_lines)
                            chunk_lines.clear()
                            try:
                                objs = json.loads(payload)
                            except json.JSONDecodeError as exc:
                                log(f"pw-dump JSON decode error: {exc}")
                                continue
                            if isinstance(objs, list):
                                self.handle_pw_objects(objs)

                if (
                    self.hid_fd is None
                    and self.retry_hid_at is not None
                    and time.monotonic() >= self.retry_hid_at
                ):
                    if not self.open_hid():
                        self.retry_hid_at = (
                            time.monotonic() + 2.0
                            if self.mv6_node_id is not None
                            else None
                        )
        finally:
            self.mv6_node_id = None
            self.pw_muted = None
            self.retry_hid_at = None
            proc.terminate()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()

    def run(self) -> None:
        try:
            while running:
                self.run_pw_session()
                if running:
                    time.sleep(1.0)
        finally:
            self.close_hid(release_off_hook=True)


def main() -> int:
    def handle_signal(signum: int, _frame: object) -> None:
        global running
        running = False

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    SyncDaemon().run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
