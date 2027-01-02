"""Curses TUI for ytlive."""
from __future__ import annotations

import curses
import queue
import threading
import time
import unicodedata

from .client import LiveChatSession
from .youtube import (
    AuthError,
    ChatMessage,
    ChatPage,
    SendError,
    SendState,
    WatchInfo,
    YouTubeError,
)

PAIR_HEADER = 1
PAIR_STATUS = 2
PAIR_SYSTEM = 3
PAIR_SUPER = 4
PAIR_MEMBER = 5
PAIR_ERROR = 6
PAIR_OK = 7
PAIR_PINNED = 8
PAIR_AUTHOR_BASE = 10
AUTHOR_COLOR_COUNT = 6

AUTHOR_COLORS = [
    curses.COLOR_CYAN,
    curses.COLOR_GREEN,
    curses.COLOR_YELLOW,
    curses.COLOR_MAGENTA,
    curses.COLOR_BLUE,
    curses.COLOR_RED,
]

TAB = chr(9)
NEWLINE = chr(10)
CR = chr(13)
CTRL_A = chr(1)
CTRL_C = chr(3)
CTRL_E = chr(5)
BACKSPACE = chr(8)
CTRL_L = chr(12)
CTRL_R = chr(18)
CTRL_U = chr(21)
CTRL_W = chr(23)
ESC = chr(27)
DEL = chr(127)


def char_width(ch: str) -> int:
    o = ord(ch)
    if ch == TAB:
        return 4
    if o < 32 or 0x7F <= o < 0xA0:
        return 0
    if o in (0x200B, 0x200C, 0x200D, 0xFE0E, 0xFE0F) or unicodedata.combining(ch):
        return 0
    if 0x1F1E6 <= o <= 0x1F1FF:
        return 1
    if 0x1F300 <= o <= 0x1FAFF or 0x2600 <= o <= 0x27BF:
        return 2
    if unicodedata.east_asian_width(ch) in ("W", "F"):
        return 2
    return 1


def display_width(text: str) -> int:
    return sum(char_width(c) for c in text)


def truncate_to_width(text: str, width: int) -> str:
    out = []
    w = 0
    for ch in text:
        cw = char_width(ch)
        if w + cw > width:
            break
        out.append(ch)
        w += cw
    return "".join(out)


def layout_runs(runs, width: int, indent: str = "  "):
    """Wrap styled text runs to width; returns a list of [(char, attr)] lines."""
    if width < 4:
        width = 4
    chars = []
    for text, attr in runs:
        for ch in text:
            chars.append((ch, attr))
    lines = []
    cur = []
    cur_w = 0
    i = 0
    n = len(chars)
    while i < n:
        ch, attr = chars[i]
        if ch == NEWLINE:
            lines.append(cur)
            cur = []
            cur_w = 0
            i += 1
            continue
        cw = char_width(ch)
        if cur_w + cw > width and cur:
            # Prefer breaking at the last space so words stay intact.
            break_at = None
            for j in range(len(cur) - 1, len(indent), -1):
                if cur[j][0] == " ":
                    break_at = j
                    break
            if break_at is not None and break_at >= len(indent) + 1:
                rest = cur[break_at + 1:]
                lines.append(cur[:break_at])
                cur = [(c, 0) for c in indent] + rest
            else:
                lines.append(cur)
                cur = [(c, 0) for c in indent]
            cur_w = sum(char_width(c) for c, _ in cur)
            continue
        cur.append((ch, attr))
        cur_w += cw
        i += 1
    lines.append(cur)
    return lines


class ColorScheme:
    def __init__(self, use_color: bool):
        self.use_color = use_color

    def pair(self, n: int) -> int:
        if not self.use_color:
            return 0
        try:
            return curses.color_pair(n)
        except curses.error:
            return 0

    def author(self, name: str) -> int:
        idx = sum(ord(c) for c in name) % AUTHOR_COLOR_COUNT
        return self.pair(PAIR_AUTHOR_BASE + idx) | curses.A_BOLD

    @property
    def header(self) -> int:
        return self.pair(PAIR_HEADER) | curses.A_BOLD | curses.A_REVERSE

    @property
    def status(self) -> int:
        return self.pair(PAIR_STATUS) | curses.A_REVERSE

    @property
    def system(self) -> int:
        return self.pair(PAIR_SYSTEM) | curses.A_DIM

    @property
    def superchat(self) -> int:
        return self.pair(PAIR_SUPER) | curses.A_BOLD

    @property
    def member(self) -> int:
        return self.pair(PAIR_MEMBER) | curses.A_BOLD

    @property
    def pinned(self) -> int:
        return self.pair(PAIR_PINNED) | curses.A_BOLD

    @property
    def error(self) -> int:
        return self.pair(PAIR_ERROR) | curses.A_BOLD

    @property
    def ok(self) -> int:
        return self.pair(PAIR_OK) | curses.A_BOLD


def init_colors(use_color: bool) -> ColorScheme:
    if not use_color or not curses.has_colors():
        return ColorScheme(False)
    try:
        curses.start_color()
    except curses.error:
        return ColorScheme(False)
    try:
        curses.use_default_colors()
        bg = -1
    except curses.error:
        bg = curses.COLOR_BLACK
    definitions = [
        (PAIR_HEADER, curses.COLOR_BLACK, curses.COLOR_CYAN),
        (PAIR_STATUS, curses.COLOR_WHITE, curses.COLOR_BLUE),
        (PAIR_SYSTEM, curses.COLOR_BLUE, bg),
        (PAIR_SUPER, curses.COLOR_YELLOW, bg),
        (PAIR_MEMBER, curses.COLOR_MAGENTA, bg),
        (PAIR_ERROR, curses.COLOR_RED, bg),
        (PAIR_OK, curses.COLOR_GREEN, bg),
        (PAIR_PINNED, curses.COLOR_CYAN, bg),
    ]
    for i, color in enumerate(AUTHOR_COLORS):
        definitions.append((PAIR_AUTHOR_BASE + i, color, bg))
    for n, fg, bgc in definitions:
        try:
            curses.init_pair(n, fg, bgc)
        except curses.error:
            pass
    return ColorScheme(True)


def badge_prefix(msg: ChatMessage) -> str:
    parts = []
    for b in msg.badges:
        if b == "owner":
            parts.append("[OWNER]")
        elif b == "mod":
            parts.append("[MOD]")
        elif b == "member":
            parts.append("[MEMBER]")
        elif b == "verified":
            parts.append("[✓]")
    return (" ".join(parts) + " ") if parts else ""


def message_runs(msg: ChatMessage, colors: ColorScheme):
    """Return styled runs for one chat message."""
    if msg.kind == "system":
        return [("· " + msg.text, colors.system)]
    if msg.kind == "pinned":
        return [("📌 Pinned: ", colors.pinned), (msg.author + ": ", colors.author(msg.author)), (msg.text, colors.pinned)]
    if msg.kind == "superchat":
        prefix = f"★ {msg.author} [{msg.amount or 'Super Chat'}]: "
        return [(prefix, colors.superchat), (msg.text, colors.superchat)]
    if msg.kind == "supersticker":
        return [(f"★ {msg.author} [{msg.amount or 'Super Sticker'}] {msg.text}", colors.superchat)]
    if msg.kind == "membership":
        return [(f"✦ {msg.author} {msg.text}", colors.member)]
    if msg.kind == "gift":
        return [(f"🎁 {msg.author} {msg.text}", colors.member)]
    runs = []
    prefix = badge_prefix(msg)
    if prefix:
        runs.append((prefix, colors.member))
    runs.append((msg.author + ": ", colors.author(msg.author)))
    runs.append((msg.text, 0))
    return runs


class ChatWorker(threading.Thread):
    """Background thread that polls chat and checks send state."""

    def __init__(self, session: LiveChatSession, events: "queue.Queue", stop: threading.Event):
        super().__init__(daemon=True)
        self.session = session
        self.events = events
        self.stop = stop

    def run(self):
        backoff = 1.0
        failures = 0
        while not self.stop.is_set():
            try:
                page = self.session.poll()
                failures = 0
                backoff = 1.0
                self.events.put(("page", page))
                if not self.session.send_state_checked:
                    try:
                        state = self.session.check_send_state()
                        self.events.put(("send-state", state))
                    except Exception as e:
                        self.events.put(("send-state", SendState(enabled=False, reason=str(e))))
                if self.session.ended:
                    self.events.put(("status", "chat ended"))
                    self.stop.wait(2.0)
                    continue
                delay = max(1.0, min(30.0, page.timeout_ms / 1000.0))
                self.stop.wait(delay)
            except Exception as e:
                failures += 1
                self.events.put(("error", str(e)))
                if failures >= 3 and not self.stop.is_set():
                    try:
                        info = self.session.connect()
                        self.events.put(("info", info))
                        self.events.put(("status", "reconnected"))
                        failures = 0
                        backoff = 1.0
                        continue
                    except Exception as e2:
                        self.events.put(("error", str(e2)))
                self.stop.wait(backoff)
                backoff = min(30.0, backoff * 2)


class SendWorker(threading.Thread):
    def __init__(self, session: LiveChatSession, requests: "queue.Queue", events: "queue.Queue", stop: threading.Event):
        super().__init__(daemon=True)
        self.session = session
        self.requests = requests
        self.events = events
        self.stop = stop

    def run(self):
        while not self.stop.is_set():
            try:
                text = self.requests.get(timeout=0.2)
            except queue.Empty:
                continue
            if text is None:
                break
            try:
                self.session.send(text)
                self.events.put(("send-ok", text))
            except Exception as e:
                self.events.put(("send-error", (text, str(e))))


class App:
    def __init__(self, stdscr, session: LiveChatSession, info: WatchInfo, use_color: bool = True):
        self.scr = stdscr
        self.session = session
        self.info = info
        self.colors = init_colors(use_color)
        self.messages: list[ChatMessage] = []
        self.deleted: set[str] = set()
        self.pinned: ChatMessage | None = None
        self.input: list[str] = []
        self.cursor = 0
        self.scroll = 0
        self.new_while_scrolled = 0
        self.events: "queue.Queue" = queue.Queue()
        self.send_requests: "queue.Queue" = queue.Queue()
        self.stop = threading.Event()
        self.status_message = ""
        self.status_attr = 0
        self.status_until = 0.0
        self.conn_state = "connecting"
        self.send_state: SendState | None = None
        self._layout_key = None
        self._layout = []
        self.last_error = ""
        self.quit = False
        self.chat_worker = ChatWorker(session, self.events, self.stop)
        self.send_worker = SendWorker(session, self.send_requests, self.events, self.stop)

    def start(self):
        self.chat_worker.start()
        self.send_worker.start()

    def stop_workers(self):
        self.stop.set()
        try:
            self.send_requests.put_nowait(None)
        except Exception:
            pass

    def flash(self, text: str, attr: int = 0, seconds: float = 4.0):
        self.status_message = text
        self.status_attr = attr
        self.status_until = time.time() + seconds

    def handle_event(self, kind: str, payload):
        if kind == "page":
            page: ChatPage = payload
            for msg in page.messages:
                self.messages.append(msg)
            for mid in page.deleted_ids:
                self.deleted.add(mid)
            for pin in page.pinned:
                self.pinned = pin
            if page.messages:
                if self.scroll > 0:
                    self.new_while_scrolled += len(page.messages)
                self.conn_state = "connected"
                self.last_error = ""
        elif kind == "info":
            self.info = payload
        elif kind == "send-state":
            self.send_state = payload
        elif kind == "status":
            self.conn_state = str(payload)
        elif kind == "error":
            self.conn_state = "reconnecting"
            self.last_error = str(payload)
        elif kind == "send-ok":
            self.flash("Sent", self.colors.ok)
        elif kind == "send-error":
            text, err = payload
            if not self.input:
                self.input = list(text)
                self.cursor = len(self.input)
            self.flash("Send failed: " + err, self.colors.error, 6.0)

    def drain_events(self):
        while True:
            try:
                kind, payload = self.events.get_nowait()
            except queue.Empty:
                break
            self.handle_event(kind, payload)

    def build_lines(self, width: int):
        visible = [m for m in self.messages if m.id not in self.deleted]
        key = (width, len(self.messages), len(self.deleted), self.pinned.id if self.pinned else None)
        if key == self._layout_key:
            return self._layout
        lines = []
        if self.pinned is not None:
            lines.extend(layout_runs(message_runs(self.pinned, self.colors), width))
            lines.append([])
        for msg in visible:
            lines.extend(layout_runs(message_runs(msg, self.colors), width))
        self._layout = lines
        self._layout_key = key
        return lines

    def draw_line(self, y: int, x: int, cells, width: int, base_attr: int = 0):
        if y < 0:
            return
        col = 0
        i = 0
        n = len(cells)
        while i < n and col < width:
            attr = cells[i][1] | base_attr
            chunk = []
            while i < n and (cells[i][1] | base_attr) == attr:
                ch = cells[i][0]
                if ch == TAB:
                    ch = " "
                cw = char_width(ch)
                if col + cw > width:
                    i = n
                    break
                chunk.append(ch)
                col += cw
                i += 1
            if chunk:
                try:
                    self.scr.addstr(y, x, "".join(chunk), attr)
                except curses.error:
                    pass
                x += sum(char_width(c) for c in chunk)

    def draw(self):
        self.scr.erase()
        h, w = self.scr.getmaxyx()
        if h < 6 or w < 20:
            try:
                self.scr.addstr(0, 0, "Terminal too small")
            except curses.error:
                pass
            self.scr.noutrefresh()
            curses.doupdate()
            return
        # Header
        title = self.info.title or self.info.video_id
        channel = self.info.channel or ""
        left = f" ytlive » {channel} - {title}"
        header = truncate_to_width(left, w - 1)
        header = header + " " * max(0, w - 1 - display_width(header))
        try:
            self.scr.addstr(0, 0, header, self.colors.header)
        except curses.error:
            pass
        chat_top = 1
        chat_height = h - 3
        lines = self.build_lines(max(1, w - 1))
        total = len(lines)
        max_scroll = max(0, total - chat_height)
        if self.scroll > max_scroll:
            self.scroll = max_scroll
        end = total - self.scroll
        start = max(0, end - chat_height)
        for row in range(chat_height):
            li = start + row
            if li < total:
                self.draw_line(chat_top + row, 0, lines[li], w - 1)
        # Input line
        inrow = h - 2
        prompt = "> "
        try:
            self.scr.addstr(inrow, 0, prompt)
        except curses.error:
            pass
        avail = max(1, w - len(prompt) - 1)
        text = "".join(self.input)
        cursor_col = display_width(text[: self.cursor])
        offset = 0
        if cursor_col >= avail:
            offset = cursor_col - avail + 1
        shown = []
        col = 0
        for ch in text:
            cw = char_width(ch)
            if col + cw > offset and col + cw <= offset + avail:
                shown.append(ch)
            col += cw
        try:
            self.scr.addstr(inrow, len(prompt), "".join(shown))
        except curses.error:
            pass
        # Status line
        srow = h - 1
        if self.status_message and time.time() < self.status_until:
            status_text = self.status_message
            status_attr = self.status_attr or self.colors.status
        else:
            self.status_message = ""
            parts = []
            if self.conn_state == "connected":
                backend = getattr(self.session, "backend_name", "")
                parts.append("connected" + (" [" + backend + "]" if backend else ""))
            elif self.conn_state == "chat ended":
                parts.append("chat ended")
            elif self.conn_state == "reconnecting":
                parts.append("reconnecting")
                if self.last_error:
                    parts.append(self.last_error)
            else:
                parts.append(self.conn_state)
            if self.scroll > 0:
                parts.append(f"scrolled {self.scroll} lines ({self.new_while_scrolled} new) - Esc for latest")
            if self.send_state is None:
                parts.append("checking sign-in...")
            elif self.send_state.enabled:
                who = self.send_state.author or "signed in"
                parts.append(f"sending as {who} ({len(self.input)}/{self.send_state.max_length})")
            else:
                parts.append("read-only: " + (self.send_state.reason or "not signed in"))
            status_text = " " + " | ".join(parts)
            status_attr = self.colors.status
        status_text = truncate_to_width(status_text, w - 1)
        status_text = status_text + " " * max(0, w - 1 - display_width(status_text))
        try:
            self.scr.addstr(srow, 0, status_text, status_attr)
        except curses.error:
            pass
        # Place the terminal cursor on the input line.
        try:
            self.scr.move(inrow, min(w - 2, len(prompt) + cursor_col - offset))
        except curses.error:
            pass
        self.scr.noutrefresh()
        curses.doupdate()

    def submit(self):
        text = "".join(self.input).strip()
        if not text:
            return
        if self.send_state is None:
            self.flash("Still checking sign-in...", self.colors.status)
            return
        if not self.send_state.enabled:
            self.flash("Read-only: " + (self.send_state.reason or "not signed in"), self.colors.error)
            return
        if len(text) > self.send_state.max_length:
            self.flash(f"Too long ({len(text)}/{self.send_state.max_length})", self.colors.error)
            return
        self.input = []
        self.cursor = 0
        self.flash("Sending...", self.colors.status)
        self.send_requests.put(text)

    def handle_key(self, key):
        if key == -1:
            return
        if key == CTRL_C:
            self.quit = True
            return
        if key == curses.KEY_RESIZE:
            self._layout_key = None
            return
        if key in (NEWLINE, CR, curses.KEY_ENTER):
            self.submit()
            return
        if key == CTRL_U:
            self.input = []
            self.cursor = 0
            return
        if key == CTRL_W:
            while self.cursor > 0 and self.input[self.cursor - 1] == " ":
                del self.input[self.cursor - 1]
                self.cursor -= 1
            while self.cursor > 0 and self.input[self.cursor - 1] != " ":
                del self.input[self.cursor - 1]
                self.cursor -= 1
            return
        if key == ESC:
            self.scroll = 0
            self.new_while_scrolled = 0
            return
        if key in (curses.KEY_BACKSPACE, DEL, BACKSPACE):
            if self.cursor > 0:
                del self.input[self.cursor - 1]
                self.cursor -= 1
            return
        if key == curses.KEY_DC:
            if self.cursor < len(self.input):
                del self.input[self.cursor]
            return
        if key == curses.KEY_LEFT:
            self.cursor = max(0, self.cursor - 1)
            return
        if key == curses.KEY_RIGHT:
            self.cursor = min(len(self.input), self.cursor + 1)
            return
        if key == CTRL_A:
            self.cursor = 0
            return
        if key == CTRL_E:
            self.cursor = len(self.input)
            return
        if key == curses.KEY_UP:
            self.scroll += 1
            return
        if key == curses.KEY_DOWN:
            self.scroll = max(0, self.scroll - 1)
            if self.scroll == 0:
                self.new_while_scrolled = 0
            return
        if key == curses.KEY_PPAGE:
            h, _ = self.scr.getmaxyx()
            self.scroll += max(1, h - 4)
            return
        if key == curses.KEY_NPAGE:
            h, _ = self.scr.getmaxyx()
            self.scroll = max(0, self.scroll - max(1, h - 4))
            if self.scroll == 0:
                self.new_while_scrolled = 0
            return
        if key == curses.KEY_HOME:
            self.scroll = 10 ** 9
            return
        if key == curses.KEY_END:
            self.scroll = 0
            self.new_while_scrolled = 0
            return
        if key == CTRL_L:
            try:
                curses.clearok(self.scr, True)
            except curses.error:
                pass
            self._layout_key = None
            return
        if key == CTRL_R:
            self.send_state = None
            self.session.send_state_checked = False
            self.session.cookies = None
            self.session._cookie_candidates = None
            self.flash("Rechecking sign-in...", self.colors.status)
            return
        if isinstance(key, str) and (key.isprintable() or key == " "):
            self.input.insert(self.cursor, key)
            self.cursor += 1

    def run(self):
        self.start()
        try:
            curses.curs_set(1)
        except curses.error:
            pass
        self.scr.keypad(True)
        self.scr.timeout(100)
        try:
            while not self.quit:
                self.drain_events()
                self.draw()
                try:
                    key = self.scr.get_wch()
                except curses.error:
                    key = -1
                except KeyboardInterrupt:
                    break
                self.handle_key(key)
        finally:
            self.stop_workers()


def run_tui(session: LiveChatSession, info: WatchInfo, use_color: bool = True) -> int:
    def _main(stdscr):
        app = App(stdscr, session, info, use_color=use_color)
        app.run()
        return 0

    return curses.wrapper(_main)
