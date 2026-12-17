#!/usr/bin/env python3
"""Worker-level model fallback (every 5m, no-agent).

Kanban workers are pinned per card and do NOT use the gateway fallback
chain: a rate-limited DeepSeek card just requeues and retries DeepSeek. This
walks each rate-limited open card one step down the chain
  opencode-go/deepseek-v4.1-flash -> nano-gpt/deepseek/deepseek-v4-flash-latest
and trips the global exhaustion flag (so NEW tasks pin NanoGPT) when the
window shows a provider-wide quota wall. Silent unless it acts.
"""
import importlib.util, os, sqlite3, time

spec = importlib.util.spec_from_file_location(
    "mp", os.path.expanduser("~/.hermes/scripts/model-policy.py"))
mp = importlib.util.module_from_spec(spec); spec.loader.exec_module(mp)

CHAIN = [
    ("deepseek-v4.1-flash", "opencode-go"),
    ("deepseek/deepseek-v4-flash-latest", "nano-gpt"),
]
# Canonical board slug on every host; the legacy per-host board is
# drained/archived and no longer scanned.
BOARDS = [
    os.path.expanduser("~/.hermes/kanban/boards/viewport/kanban.db"),
]
WINDOW_MIN = 30
FLAG_TRIP = 3


def next_step(model, provider):
    cur = (model or "", provider or "")
    for i, step in enumerate(CHAIN):
        if step == cur and i + 1 < len(CHAIN):
            return CHAIN[i + 1]
    return None


def main():
    now = int(time.time()); cut = now - WINDOW_MIN * 60
    acted, total_rl = [], 0
    for db in BOARDS:
        if not os.path.exists(db):
            continue
        c = sqlite3.connect(db); c.row_factory = sqlite3.Row
        query = (
            "SELECT r.task_id AS tid, COALESCE(r.outcome,'') AS outcome, "
            "COALESCE(r.error,'') AS error, t.model_override AS m, "
            "t.provider_override AS p, t.status AS status "
            "FROM task_runs r JOIN tasks t ON t.id = r.task_id "
            "WHERE r.started_at > ?")
        seen = set()
        for row in c.execute(query, (cut,)):
            blob = f"{row['outcome']} {row['error']}"
            if not mp.QUOTA_RE.search(blob):
                continue
            total_rl += 1
            tid = row["tid"]
            if tid in seen or row["status"] not in ("ready", "running", "blocked"):
                continue
            seen.add(tid)
            nxt = next_step(row["m"], row["p"])
            if not nxt:
                continue
            c.execute("UPDATE tasks SET model_override=?, provider_override=? WHERE id=?",
                      (nxt[0], nxt[1], tid))
            acted.append(f"{tid}: {row['m']} -> {nxt[0]}")
        c.commit(); c.close()
    tripped = False
    if total_rl >= FLAG_TRIP and not mp.exhausted_flag():
        mp.trip_flag(f"worker fallback: {total_rl} rate-limited runs in {WINDOW_MIN}m")
        tripped = True
    if acted or tripped:
        msg = (f"worker-fallback: {len(acted)} card(s) stepped down; "
               f"flag_tripped={tripped}; window_hits={total_rl}")
        for line in acted[:8]:
            msg += f"\n  {line}"
        print(msg)


if __name__ == "__main__":
    main()
