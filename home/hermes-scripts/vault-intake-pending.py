#!/usr/bin/env python3
"""Stable monitor source for the `obsidian-intake` cron in the archiver profile.

The manager creates the cron job as a runtime entry with
`--monitor-script vault-intake-pending.py` after the flake switch installs this
script into `~/.hermes/profiles/archiver/scripts/`. The monitor output decides
whether the cron wakes the archiver model:

- `pending: none` when no reference capture is waiting in the vault's Intake/
  directory;
- one sorted line `<filename> <first16-of-sha256>` per pending file otherwise.

Pickup is instant by design (owner preference, 2026-12-21): the inotify
watcher fires the cron on every save and the monitor reports any file
present, with no mtime/quiet gate. Authors must therefore only drop a file
into Intake/ once it is finished — editing in place will be picked up
mid-edit. (A 60s settle gate existed briefly and was removed at the owner's
request.)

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


def pending_files(root: Path) -> list[str]:
    lines: list[str] = []
    try:
        entries = sorted(os.scandir(root), key=lambda entry: entry.name)
    except OSError as exc:
        print(f"vault-intake-pending: cannot read {root}: {exc}", file=sys.stderr)
        return lines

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
