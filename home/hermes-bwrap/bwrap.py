"""Bubblewrap profile construction and execution for the Hermes ``bwrap`` plugin.

The profile is deliberately narrow: the host toolchain is read-only, the
workspace is the only persistent write, ``$HOME`` is a synthetic tmpfs, and
the network namespace is empty unless the caller opts in. It is a same-kernel
jail for fallible agents, not a VM.
"""

from __future__ import annotations

import os
import shutil
import signal
import subprocess
import threading
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Mapping, Optional

GIB = 1024 ** 3
MAX_TMP_BYTES = 4 * GIB
MAX_HOME_BYTES = 2 * GIB

# Directories that must never be handed to an agent as a writable workspace.
PROTECTED_WORKSPACES: frozenset[str] = frozenset({
    "/", "/nix", "/etc", "/usr", "/bin", "/sbin", "/lib", "/lib64",
    "/proc", "/sys", "/dev", "/tmp", "/run", "/var", "/boot", "/home",
})

# Sandbox-owned state directories mapped into the synthetic home.
STATE_BINDS: tuple[tuple[str, str], ...] = (
    ("cache", ".cache"),
    ("npm", ".npm"),
    ("cargo", ".cargo"),
    ("go", "go"),
    ("config", ".config"),
    ("data", ".local/share"),
)

# Accept camelCase aliases from dsh-bwrap config as well as snake_case.
_CONFIG_ALIASES: dict[str, str] = {
    "bwrapPath": "bwrap_path",
    "stateDir": "state_dir",
    "wrapBash": "wrap_terminal",
    "wrapTerminal": "wrap_terminal",
    "defaultNetwork": "default_network",
    "allowUserNamespaces": "allow_user_namespaces",
    "maxOutputChars": "max_output_chars",
    "timeoutMs": "timeout_ms",
}

DEFAULT_CONFIG: dict[str, Any] = {
    "bwrap_path": "bwrap",
    "state_dir": str(Path.home() / ".local" / "state" / "agent-sandbox"),
    "wrap_terminal": True,
    "default_network": False,
    "allow_user_namespaces": False,
    "gpu": False,
    "max_output_chars": 60000,
    "timeout_ms": 120000,
}


@dataclass(frozen=True)
class BwrapInfo:
    path: str
    version: str


@dataclass(frozen=True)
class RunResult:
    stdout: str
    stderr: str
    exit_code: Optional[int]
    signal_name: Optional[str]
    timed_out: bool
    interrupted: bool
    truncated: bool
    timeout_ms: int


@dataclass(frozen=True)
class DoctorRow:
    ok: bool
    label: str
    detail: str


def normalize_config(raw: Optional[Mapping[str, Any]] = None) -> dict[str, Any]:
    """Merge and validate plugin configuration."""
    config = dict(DEFAULT_CONFIG)
    if raw:
        for key, value in raw.items():
            if value is None:
                continue
            canonical = _CONFIG_ALIASES.get(key, key)
            config[canonical] = value

    for key in ("bwrap_path", "state_dir"):
        val = config.get(key)
        if not isinstance(val, str) or not val.strip():
            raise ValueError(f"bwrap: config.{key} must be a non-empty string")

    for key in ("wrap_terminal", "default_network", "allow_user_namespaces", "gpu"):
        val = config.get(key)
        if not isinstance(val, bool):
            raise ValueError(f"bwrap: config.{key} must be a boolean")

    for key in ("max_output_chars", "timeout_ms"):
        val = config.get(key)
        if isinstance(val, bool) or not isinstance(val, (int, float)) or val <= 0:
            raise ValueError(f"bwrap: config.{key} must be a positive number")
        config[key] = int(val)

    config["state_dir"] = os.path.abspath(os.path.expanduser(config["state_dir"]))
    return config


def _canonical_dir(value: str, label: str) -> str:
    if not isinstance(value, str) or not value or not os.path.isabs(value):
        raise ValueError(f"bwrap: {label} must be an absolute path")
    if not os.path.exists(value):
        raise ValueError(f"bwrap: {label} does not exist: {value}")
    resolved = os.path.realpath(value)
    if not os.path.isdir(resolved):
        raise ValueError(f"bwrap: {label} is not a directory: {value}")
    return resolved


def _find_bash() -> str:
    for candidate in ("/run/current-system/sw/bin/bash", "/bin/bash", "/usr/bin/bash"):
        if os.path.exists(candidate):
            return candidate
    found = shutil.which("bash")
    if found:
        return found
    raise FileNotFoundError("bwrap: no bash executable found for the jail")


def resolve_bwrap(config: Optional[Mapping[str, Any]] = None) -> BwrapInfo:
    """Resolve the bubblewrap binary and its version."""
    cfg = config or DEFAULT_CONFIG
    candidates = [
        str(cfg.get("bwrap_path") or "bwrap"),
        "/run/current-system/sw/bin/bwrap",
        "/usr/bin/bwrap",
        "/usr/local/bin/bwrap",
    ]
    seen: set[str] = set()
    for candidate in candidates:
        if candidate in seen:
            continue
        seen.add(candidate)
        if os.path.isabs(candidate) and not os.path.exists(candidate):
            continue
        try:
            probe = subprocess.run(
                [candidate, "--version"],
                capture_output=True,
                text=True,
                timeout=3,
                check=False,
            )
        except OSError:
            continue
        if probe.returncode == 0:
            version = (probe.stdout or "").strip().splitlines()[0] if (probe.stdout or "").strip() else "unknown"
            resolved = candidate if os.path.isabs(candidate) else (shutil.which(candidate) or candidate)
            return BwrapInfo(path=resolved, version=version)

    raise FileNotFoundError(
        "bwrap: bubblewrap not found. Install it (on NixOS: nix shell nixpkgs#bubblewrap) "
        "or set plugins.entries.bwrap.settings.bwrap_path to the bwrap executable."
    )


def ensure_state_dirs(state_dir: str) -> str:
    """Create the sandbox-owned state directories."""
    if not os.path.isabs(state_dir):
        raise ValueError("bwrap: state_dir must be absolute")
    for sub, _target in STATE_BINDS:
        path = os.path.join(state_dir, sub)
        os.makedirs(path, mode=0o700, exist_ok=True)
    if not os.access(state_dir, os.W_OK):
        raise PermissionError(f"bwrap: state_dir is not writable: {state_dir}")
    return state_dir


def _add_optional_ro_bind(args: list[str], source: str, target: str) -> None:
    if os.path.exists(source):
        args.extend(["--ro-bind", source, target])


def build_bwrap_args(
    *,
    workspace: str,
    state_dir: str,
    command: str,
    home: Optional[str] = None,
    network: bool = False,
    read_only: bool = False,
    allow_user_namespaces: bool = False,
    gpu: bool = False,
) -> list[str]:
    """Build the complete bwrap argument vector (without the bwrap binary).

    Mount order matters: the synthetic home is mounted first, then the
    workspace is bound over it so a workspace inside ``$HOME`` stays visible
    instead of being shadowed by the tmpfs.
    """
    if not isinstance(command, str) or not command.strip():
        raise ValueError("bwrap: command must be a non-empty string")
    ws = _canonical_dir(workspace, "workspace")
    home_path = _canonical_dir(home or str(Path.home()), "home")
    if ws in PROTECTED_WORKSPACES:
        raise ValueError(f"bwrap: refusing to use {ws} as a writable workspace")
    if ws == home_path or home_path.startswith(ws + os.sep):
        raise ValueError("bwrap: workspace must not be the home directory or an ancestor of it")

    ensure_state_dirs(state_dir)
    bash = _find_bash()

    args: list[str] = [
        "--unshare-all", "--unshare-user", "--cap-drop", "ALL",
        "--die-with-parent", "--new-session", "--hostname", "agent-sandbox",
        "--ro-bind", "/nix", "/nix",
    ]
    _add_optional_ro_bind(args, "/run/current-system", "/run/current-system")
    _add_optional_ro_bind(args, "/usr", "/usr")
    args.extend(["--ro-bind", "/etc", "/etc"])
    if os.path.exists("/etc/ssh"):
        args.extend(["--tmpfs", "/etc/ssh"])
    args.extend(["--tmpfs", "/bin", "--symlink", bash, "/bin/bash", "--symlink", bash, "/bin/sh"])
    args.extend(["--proc", "/proc", "--dev", "/dev"])
    args.extend(["--size", str(MAX_TMP_BYTES), "--tmpfs", "/tmp"])
    args.extend(["--dir", "/run"])
    if network:
        _add_optional_ro_bind(args, "/run/systemd/resolve", "/run/systemd/resolve")
    args.extend(["--size", str(MAX_HOME_BYTES), "--tmpfs", home_path])
    for sub, target in STATE_BINDS:
        args.extend(["--bind", os.path.join(state_dir, sub), os.path.join(home_path, target)])
    args.extend(["--ro-bind" if read_only else "--bind", ws, ws])

    if gpu:
        if os.path.exists("/dev/dri"):
            args.extend(["--dev-bind", "/dev/dri", "/dev/dri"])
        if os.path.exists("/dev/kfd"):
            args.extend(["--dev-bind", "/dev/kfd", "/dev/kfd"])
        _add_optional_ro_bind(args, "/run/opengl-driver", "/run/opengl-driver")

    if not allow_user_namespaces:
        args.append("--disable-userns")
    if network:
        args.append("--share-net")

    user = os.environ.get("USER") or "agent"
    path_parts = [
        "/run/current-system/sw/bin",
        f"/etc/profiles/per-user/{user}/bin",
        "/usr/bin",
        "/bin",
        os.environ.get("PATH", ""),
    ]
    path_env = os.pathsep.join(part for part in path_parts if part)
    cert = next(
        (p for p in ("/etc/ssl/certs/ca-bundle.crt", "/etc/ssl/certs/ca-certificates.crt") if os.path.exists(p)),
        None,
    )

    args.extend([
        "--clearenv",
        "--setenv", "HOME", home_path,
        "--setenv", "USER", user,
        "--setenv", "LOGNAME", user,
        "--setenv", "SHELL", "/bin/bash",
        "--setenv", "TERM", os.environ.get("TERM") or "xterm-256color",
        "--setenv", "LANG", os.environ.get("LANG") or "C.UTF-8",
        "--setenv", "TMPDIR", "/tmp",
        "--setenv", "PAGER", "cat",
        "--setenv", "GIT_PAGER", "cat",
        "--setenv", "PATH", path_env,
        "--setenv", "XDG_RUNTIME_DIR", "/tmp/runtime",
        "--setenv", "XDG_CACHE_HOME", os.path.join(home_path, ".cache"),
        "--setenv", "XDG_CONFIG_HOME", os.path.join(home_path, ".config"),
        "--setenv", "XDG_DATA_HOME", os.path.join(home_path, ".local/share"),
    ])
    if cert is not None:
        args.extend(["--setenv", "SSL_CERT_FILE", cert])
    args.extend(["--chdir", ws, "--", "bash", "-c", command])
    return args


def run_bwrap(
    *,
    bwrap_path: str,
    args: list[str],
    timeout_ms: int,
    max_output_chars: int,
) -> RunResult:
    """Run one bwrap command, capturing bounded stdout and stderr."""
    if timeout_ms <= 0:
        raise ValueError("bwrap: timeout_ms must be positive")
    if max_output_chars <= 0:
        raise ValueError("bwrap: max_output_chars must be positive")

    proc = subprocess.Popen(
        [bwrap_path, *args],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )

    cap_at = max(max_output_chars * 2, 4096)
    truncated = False
    trunc_lock = threading.Lock()
    buffers: dict[str, str] = {"stdout": "", "stderr": ""}

    def _drain(stream, key: str) -> None:
        nonlocal truncated
        if stream is None:
            return
        buf = ""
        try:
            while True:
                chunk = stream.read(8192)
                if not chunk:
                    break
                buf += chunk.decode("utf-8", errors="replace")
                if len(buf) > cap_at:
                    buf = buf[-max_output_chars:]
                    with trunc_lock:
                        truncated = True
        finally:
            stream.close()
        if len(buf) > max_output_chars:
            buf = buf[-max_output_chars:]
            with trunc_lock:
                truncated = True
        buffers[key] = buf

    t_out = threading.Thread(target=_drain, args=(proc.stdout, "stdout"), daemon=True)
    t_err = threading.Thread(target=_drain, args=(proc.stderr, "stderr"), daemon=True)
    t_out.start()
    t_err.start()

    timed_out = False
    try:
        proc.wait(timeout=timeout_ms / 1000.0)
    except subprocess.TimeoutExpired:
        timed_out = True
        proc.kill()
        proc.wait()

    t_out.join(timeout=5)
    t_err.join(timeout=5)

    rc = proc.returncode
    signal_name: Optional[str] = None
    exit_code: Optional[int] = rc
    if rc is not None and rc < 0:
        exit_code = None
        try:
            signal_name = signal.Signals(-rc).name
        except ValueError:
            signal_name = f"SIG{-rc}"

    return RunResult(
        stdout=buffers["stdout"],
        stderr=buffers["stderr"],
        exit_code=exit_code,
        signal_name=signal_name,
        timed_out=timed_out,
        interrupted=False,
        truncated=truncated,
        timeout_ms=timeout_ms,
    )


def format_run(result: RunResult) -> str:
    """Render a finished run into model- and user-facing text."""
    body = result.stdout
    if result.stderr:
        if body and not body.endswith("\n"):
            body += "\n"
        body += f"[stderr]\n{result.stderr}"
    if not body.strip():
        body = "(no output)"
    if result.truncated:
        body += "\n[output truncated]"
    if result.interrupted:
        body += "\n[interrupted]"
    elif result.timed_out:
        body += f"\n[timed out after {result.timeout_ms}ms]"
    elif result.signal_name is not None:
        body += f"\n[killed by {result.signal_name}]"
    elif result.exit_code not in (0, None):
        body += f"\n[exit code: {result.exit_code}]"
    return body


def _read_fact(path: str) -> Optional[str]:
    try:
        return Path(path).read_text(encoding="utf-8").strip()
    except OSError:
        return None


def doctor_checks(config: Mapping[str, Any]) -> list[DoctorRow]:
    """Environment checks for ``/bwrap doctor``."""
    checks: list[DoctorRow] = []
    try:
        info = resolve_bwrap(config)
        checks.append(DoctorRow(True, "bwrap", f"{info.version} ({info.path})"))
    except Exception as exc:
        checks.append(DoctorRow(False, "bwrap", str(exc)))
        return checks

    userns_clone = _read_fact("/proc/sys/kernel/unprivileged_userns_clone")
    max_userns = _read_fact("/proc/sys/user/max_user_namespaces")
    if userns_clone is None:
        try:
            userns_ok = int(max_userns or "0") > 0
        except ValueError:
            userns_ok = False
        userns_detail = f"max_user_namespaces={max_userns or '?'}"
    else:
        userns_ok = userns_clone == "1"
        userns_detail = f"unprivileged_userns_clone={userns_clone}"
    checks.append(DoctorRow(userns_ok, "user namespaces", userns_detail))

    filesystems = _read_fact("/proc/filesystems") or ""
    has_overlay = any(line.strip().endswith("overlay") for line in filesystems.splitlines())
    checks.append(DoctorRow(has_overlay, "kernel overlayfs", "host supports overlay mounts"))
    checks.append(DoctorRow(os.path.exists("/nix/store"), "nix store", "/nix ro mount source"))
    checks.append(DoctorRow(
        os.path.exists("/run/systemd/resolve"),
        "dns files",
        "/run/systemd/resolve for networked runs",
    ))

    help_proc = subprocess.run(
        [info.path, "--help"],
        capture_output=True,
        text=True,
        timeout=3,
        check=False,
    )
    help_text = (help_proc.stdout or "") + (help_proc.stderr or "")
    checks.append(DoctorRow("--disable-userns" in help_text, "--disable-userns", "bwrap 0.8+"))

    probe = subprocess.run(
        [
            info.path,
            "--unshare-all", "--unshare-user",
            "--ro-bind", "/nix", "/nix",
            "--ro-bind", "/bin", "/bin",
            "--proc", "/proc", "--dev", "/dev",
            "--", "/bin/sh", "-c", "true",
        ],
        capture_output=True,
        text=True,
        timeout=5,
        check=False,
    )
    probe_detail = (
        "bwrap can build a namespace"
        if probe.returncode == 0
        else ((probe.stderr or "").strip() or f"exit {probe.returncode}")
    )
    checks.append(DoctorRow(probe.returncode == 0, "functional probe", probe_detail))

    try:
        ensure_state_dirs(str(config["state_dir"]))
        checks.append(DoctorRow(True, "state dir", str(config["state_dir"])))
    except Exception as exc:
        checks.append(DoctorRow(False, "state dir", str(exc)))

    return checks
