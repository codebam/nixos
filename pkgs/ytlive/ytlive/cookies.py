"""Read browser cookies so ytlive can send chat using an existing YouTube login.

Reading chat needs no cookies at all. Sending a message through YouTube's
InnerTube API needs a signed-in browser session (the SAPISID cookie signs each
request with a SAPISIDHASH authorization header). We never ask for or store a
Google password: we read the cookies the browser already has, decrypting
Chromium's OSCrypt v10 values with the key from the system keyring.
"""
from __future__ import annotations

import hashlib
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

from .aes import decrypt_cbc


class CookieError(RuntimeError):
    pass


@dataclass
class Cookie:
    name: str
    value: str
    domain: str
    path: str = "/"
    secure: bool = False
    expires: float = 0.0

    def domain_matches(self, host: str) -> bool:
        d = self.domain.lstrip(".").lower()
        host = host.lower()
        if self.domain.startswith("."):
            return host == d or host.endswith("." + d)
        return host == d


CHROMIUM_FAMILIES = {
    "chrome": {
        "dirs": ["~/.config/google-chrome", "~/.config/google-chrome-beta", "~/.config/google-chrome-unstable"],
        "app_name": "chrome",
    },
    "chromium": {
        "dirs": ["~/.config/chromium"],
        "app_name": "chromium",
    },
    "brave": {
        "dirs": ["~/.config/BraveSoftware/Brave-Browser"],
        "app_name": "brave",
    },
    "edge": {
        "dirs": ["~/.config/microsoft-edge"],
        "app_name": "microsoft-edge",
    },
}

_COOKIE_DOMAIN_SQL = "(host_key LIKE '%youtube.com' OR host_key LIKE '%google.com' OR host_key LIKE '%google.%')"


def _profile_dirs(base: Path) -> list[Path]:
    if not base.is_dir():
        return []
    out = []
    for child in sorted(base.iterdir()):
        if child.is_dir() and (child.name == "Default" or child.name.startswith("Profile ")):
            if (child / "Cookies").is_file():
                out.append(child)
    return out


def _copy_sqlite(src: Path, tmpdir: Path) -> Path:
    dst = tmpdir / "cookies.sqlite"
    shutil.copy2(src, dst)
    for suffix in ("-wal", "-shm"):
        side = src.with_name(src.name + suffix)
        if side.exists():
            shutil.copy2(side, dst.with_name(dst.name + suffix))
    return dst


def _secret_tool_lookup(app_name: str) -> str | None:
    exe = shutil.which("secret-tool")
    if not exe:
        return None
    try:
        res = subprocess.run(
            [exe, "lookup", "application", app_name],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if res.returncode != 0:
        return None
    secret = res.stdout.strip()
    return secret or None


def _chromium_keys(app_name: str) -> list[bytes]:
    """Candidate OSCrypt passwords for a Chromium-family browser, in order."""
    candidates: list[str] = []
    from_keyring = _secret_tool_lookup(app_name)
    if from_keyring:
        candidates.append(from_keyring)
    # --password-store=basic fallback used by Chromium when no keyring exists.
    candidates.append("peanuts")
    keys = []
    for pw in candidates:
        key = hashlib.pbkdf2_hmac("sha1", pw.encode("utf-8"), b"saltysalt", 1, 16)
        if key not in keys:
            keys.append(key)
    return keys


def _decrypt_chromium_value(encrypted: bytes, host_key: str, keys: list[bytes]) -> bytes | None:
    if not encrypted:
        return b""
    prefix = encrypted[:3]
    if prefix not in (b"v10", b"v11"):
        # Plain value on some builds, or an unsupported scheme (e.g. Windows v20).
        return None
    payload = encrypted[3:]
    if not payload or len(payload) % 16:
        return None
    host_hash = hashlib.sha256(host_key.encode("utf-8")).digest()
    for key in keys:
        try:
            plain = decrypt_cbc(key, b" " * 16, payload)
        except ValueError:
            continue
        if plain[:32] == host_hash:
            plain = plain[32:]
        return plain
    return None


def _read_chromium_profile(profile_dir: Path, keys: list[bytes]) -> list[Cookie]:
    with tempfile.TemporaryDirectory(prefix="ytlive-cookies-") as td:
        tmp = _copy_sqlite(profile_dir / "Cookies", Path(td))
        con = sqlite3.connect(str(tmp))
        try:
            rows = con.execute(
                f"SELECT host_key, name, value, encrypted_value, path, is_secure, expires_utc FROM cookies WHERE {_COOKIE_DOMAIN_SQL}"
            ).fetchall()
        finally:
            con.close()
    now = time.time()
    out: list[Cookie] = []
    for host_key, name, value, encrypted, path, secure, expires_utc in rows:
        expires = 0.0
        if expires_utc:
            # Chrome epoch: microseconds since 1601-01-01 UTC.
            expires = (int(expires_utc) / 1_000_000) - 11644473600
            if expires and expires < now:
                continue
        if value:
            val = value
        else:
            plain = _decrypt_chromium_value(encrypted or b"", host_key, keys)
            if plain is None:
                continue
            try:
                val = plain.decode("utf-8")
            except UnicodeDecodeError:
                val = plain.decode("latin-1", "replace")
        out.append(Cookie(name=name, value=val, domain=host_key, path=path or "/", secure=bool(secure), expires=expires))
    return out


def _load_chromium_family(family: str) -> list[Cookie]:
    spec = CHROMIUM_FAMILIES[family]
    profiles: list[tuple[float, Path]] = []
    for d in spec["dirs"]:
        for prof in _profile_dirs(Path(os.path.expanduser(d))):
            try:
                mtime = (prof / "Cookies").stat().st_mtime
            except OSError:
                mtime = 0.0
            profiles.append((mtime, prof))
    if not profiles:
        return []
    profiles.sort(reverse=True)
    keys = _chromium_keys(spec["app_name"])
    for _, prof in profiles:
        try:
            cookies = _read_chromium_profile(prof, keys)
        except (OSError, sqlite3.Error):
            continue
        if any(c.name == "SAPISID" and c.domain_matches("www.youtube.com") for c in cookies):
            return cookies
    return []


def _firefox_dbs() -> list[tuple[float, Path]]:
    roots = [
        Path(os.path.expanduser("~/.mozilla/firefox")),
        Path(os.path.expanduser("~/.var/app/org.mozilla.firefox/.mozilla/firefox")),
        Path(os.path.expanduser("~/snap/firefox/common/.mozilla/firefox")),
    ]
    dbs: list[tuple[float, Path]] = []
    for root in roots:
        if not root.is_dir():
            continue
        for child in root.iterdir():
            db = child / "cookies.sqlite"
            if db.is_file():
                dbs.append((db.stat().st_mtime, db))
    dbs.sort(reverse=True, key=lambda t: t[0])
    return dbs


def _read_firefox_db(db: Path) -> list[Cookie]:
    with tempfile.TemporaryDirectory(prefix="ytlive-cookies-") as td:
        tmp = _copy_sqlite(db, Path(td))
        con = sqlite3.connect(str(tmp))
        try:
            rows = con.execute(
                "SELECT host, name, value, path, isSecure, expiry FROM moz_cookies WHERE host LIKE '%youtube.com' OR host LIKE '%google.%'"
            ).fetchall()
        finally:
            con.close()
    return [
        Cookie(name=n, value=v, domain=h, path=p or "/", secure=bool(s), expires=float(e or 0))
        for h, n, v, p, s, e in rows
    ]


def _load_firefox() -> list[Cookie]:
    for _, db in _firefox_dbs():
        try:
            out = _read_firefox_db(db)
        except (OSError, sqlite3.Error):
            continue
        if any(c.name == "SAPISID" and c.domain_matches("www.youtube.com") for c in out):
            return out
    return []


def load_netscape_cookies(path: str) -> list[Cookie]:
    out: list[Cookie] = []
    with open(os.path.expanduser(path), "r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.strip()
            if not line or (line.startswith("#") and not line.startswith("#HttpOnly_")):
                continue
            if line.startswith("#HttpOnly_"):
                line = line[len("#HttpOnly_"):]
            parts = line.split("	")
            if len(parts) < 7:
                continue
            domain, _flag, cpath, secure, expiry, name, value = parts[:7]
            try:
                exp = float(expiry)
            except ValueError:
                exp = 0.0
            out.append(Cookie(name=name, value=value, domain=domain, path=cpath or "/", secure=secure.upper() == "TRUE", expires=exp))
    return out


def candidate_cookie_sources(source: str = "auto") -> list[tuple[str, list[Cookie]]]:
    """Return every browser profile with YouTube cookies, newest profile first.

    Each entry is (label, cookies). The caller can try them in order until one
    is still signed in to YouTube (browser profiles can hold stale sessions).
    """
    out: list[tuple[str, list[Cookie]]] = []
    if not source or source == "auto" or source in CHROMIUM_FAMILIES:
        families = tuple(CHROMIUM_FAMILIES) if source in ("auto", None, "") else (source,)
        profiles: list[tuple[float, str, Path]] = []
        for family in families:
            for d in CHROMIUM_FAMILIES[family]["dirs"]:
                for prof in _profile_dirs(Path(os.path.expanduser(d))):
                    try:
                        mtime = (prof / "Cookies").stat().st_mtime
                    except OSError:
                        mtime = 0.0
                    profiles.append((mtime, family, prof))
        profiles.sort(reverse=True, key=lambda t: t[0])
        keys_cache: dict[str, list[bytes]] = {}
        for _, family, prof in profiles:
            if family not in keys_cache:
                keys_cache[family] = _chromium_keys(CHROMIUM_FAMILIES[family]["app_name"])
            try:
                cookies = _read_chromium_profile(prof, keys_cache[family])
            except (OSError, sqlite3.Error):
                continue
            if any(c.name == "SAPISID" for c in cookies):
                out.append((f"{family} {prof.name}", cookies))
    if not source or source == "auto" or source == "firefox":
        for _, db in _firefox_dbs():
            try:
                cookies = _read_firefox_db(db)
            except (OSError, sqlite3.Error):
                continue
            if any(c.name == "SAPISID" for c in cookies):
                out.append((f"firefox {db.parent.name}", cookies))
    if source and source not in ("auto", "firefox") and source not in CHROMIUM_FAMILIES:
        if os.path.isfile(os.path.expanduser(source)):
            out.append((f"file {source}", load_netscape_cookies(source)))
        else:
            raise CookieError(f"Unknown cookie source: {source!r}")
    return out


def load_cookies(source: str = "auto") -> list[Cookie]:
    """Load cookies from the first matching browser profile, or a cookies.txt file."""
    candidates = candidate_cookie_sources(source)
    if not candidates:
        if not source or source == "auto":
            raise CookieError(
                "No signed-in YouTube cookies found in Chrome, Chromium, Brave, Edge, or Firefox. "
                "Log in to YouTube in a browser (or pass --cookies FILE for a Netscape cookies.txt)."
            )
        raise CookieError(f"No signed-in YouTube cookies found in {source}.")
    return candidates[0][1]


def youtube_cookies(cookies: list[Cookie], host: str = "www.youtube.com") -> dict[str, str]:
    out: dict[str, str] = {}
    for c in cookies:
        if c.domain_matches(host):
            out[c.name] = c.value
    return out


def cookie_header(cookies: list[Cookie], host: str = "www.youtube.com") -> str:
    jar = youtube_cookies(cookies, host)
    return "; ".join(f"{k}={v}" for k, v in jar.items())


def has_youtube_login(cookies: list[Cookie]) -> bool:
    jar = youtube_cookies(cookies)
    return bool(jar.get("SAPISID") and (jar.get("SID") or jar.get("__Secure-1PSID") or jar.get("__Secure-3PSID")))
