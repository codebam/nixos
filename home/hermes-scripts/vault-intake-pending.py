#!/usr/bin/env python3
"""Stable monitor source for the `obsidian-intake` cron in the archiver profile.

The manager creates the cron job as a runtime entry with
`--monitor-script vault-intake-pending.py` after the flake switch installs this
script into `~/.hermes/profiles/archiver/scripts/`. The monitor output decides
whether the cron wakes the archiver model:

- `pending: none` when no *settled* capture is waiting in the vault's Intake/
  directory;
- one sorted line `<filename> <first16-of-sha256>` per settled pending file
  otherwise.

A capture is settled only after it has been untouched (mtime not newer than
the cutoff) for `SETTLE_SECONDS` (60s). The watcher fires the cron on every
save, so the monitor itself enforces the debounce: a file still being edited
stays invisible until it goes quiet for a minute, and the next tick picks it
up. Untouched-but-unprocessed files from before a watcher restart also settle
by mtime age, so nothing is stranded.

Only direct children of `${HOME}/Documents/notes/Intake` are counted. README.md,
hidden files, subdirectories (including `Processed/`), and files that are not
`.md`, `.markdown`, or `.txt` are skipped. The hash is over the exact file bytes
so a tick is stable between runs; stdout carries no timestamps, mtimes, or other
run-dependent data. Read errors go to stderr and never fail the tick.
"""

from __future__ import annotations

import hashlib
import os
import sys
from pathlib import Path

INTAKE_SUBDIR = ("Documents", "notes", "Intake")
ALLOWED_SUFFIXES = {".md", ".markdown", ".txt"}


def intake_dir() -> Path:
    return Path(os.environ.get("HOME") or str(Path.home())).joinpath(*INTAKE_SUBDIR)


SETTLE_SECONDS = 60


def pending_files(root: Path) -> list[str]:
    lines: list[str] = []
    try:
        entries = sorted(os.scandir(root), key=lambda entry: entry.name)
    except OSError as exc:
        print(f"vault-intake-pending: cannot read {root}: {exc}", file=sys.stderr)
        return lines

    import time

    cutoff = time.time() - SETTLE_SECONDS
    for entry in entries:
        name = entry.name
        if name == "README.md" or name.startswith("."):
            continue
        try:
            if not entry.is_file(follow_symlinks=False):
                continue
        except OSError as exc:
            print(f"vault-intake-pending: cannot stat {name}: {exc}", file=sys.stderr)
            continue
        if Path(name).suffix.lower() not in ALLOWED_SUFFIXES:
            continue
        try:
            if entry.stat(follow_symlinks=False).st_mtime > cutoff:
                continue
        except OSError as exc:
            print(f"vault-intake-pending: cannot stat {name}: {exc}", file=sys.stderr)
            continue
        try:
            digest = hashlib.sha256(Path(entry.path).read_bytes()).hexdigest()[:16]
        except OSError as exc:
            print(f"vault-intake-pending: cannot read {name}: {exc}", file=sys.stderr)
            continue
        lines.append(f"{name} {digest}")

    return sorted(lines)


def main() -> int:
    lines = pending_files(intake_dir())
    if lines:
        for line in lines:
            print(line)
    else:
        print("pending: none")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
