"""Model policy helpers shared by cron autonomy scripts (imported via
execfile-style load in balancer/watch, or run standalone for checks).

Policy: DeepSeek V4.1 Flash (1214) on `opencode-go/deepseek-v4.1-flash` is the
default for ALL kanban work. Fall back to NanoGPT DeepSeek V4 Flash Latest
(`nano-gpt/deepseek/deepseek-v4-flash-latest`) ONLY when the primary opencode-go
chain is exhausted, detected as a provider quota/rate-limit error on a failed
card/worker.
"""
import re, sqlite3, subprocess, os

NANOGPT = ("deepseek/deepseek-v4-flash-latest", "nano-gpt")
DEEPSEEK = ("deepseek-v4.1-flash", "opencode-go")
PRIMARY = DEEPSEEK
FALLBACK = NANOGPT
# Legacy alias kept so older scripts importing EMBER still resolve cleanly.
EMBER = FALLBACK
FLAG = os.path.expanduser("~/.hermes/cache/scratch/model-fallback.state")

QUOTA_RE = re.compile(
    r"(quota|rate.?limit|too many requests|\b429\b|budget exhausted|"
    r"insufficient (?:credit|balance|quota)|payment required|\b402\b|"
    r"daily limit|usage limit|capacity exhausted|overloaded)",
    re.I)

def pin_args(model=None, provider=None):
    m, p = (model or PRIMARY[0]), (provider or PRIMARY[1])
    return ["--model", m, "--provider", p]

def exhausted_flag():
    """True if any host has tripped the primary-exhaustion flag recently.
    The flag is global (shared budget); either host tripping flips all."""
    try:
        import time
        st = os.stat(FLAG)
        return (time.time() - st.st_mtime) < 6 * 3600  # 6h validity
    except OSError:
        return False

def trip_flag(reason):
    os.makedirs(os.path.dirname(FLAG), exist_ok=True)
    with open(FLAG, "w") as f:
        f.write(reason or "opencode-go quota error\n")
    return True

def clear_flag():
    try: os.unlink(FLAG)
    except OSError: pass

def choose(board_db, default_to_ember=True):
    """Return (model, provider) for new tasks: fallback only if primary tripped."""
    if exhausted_flag():
        return FALLBACK
    return PRIMARY

def hard_failure_scan(db_path, since_minutes=65):
    """Count hard failures (gave_up / spawn_failed / repeated crashes)
    on primary-pinned work in the window. Returns (count, snippet)."""
    try:
        c = sqlite3.connect(db_path); c.row_factory = sqlite3.Row
    except Exception:
        return 0, ""
    n = 0; snippet = ""
    try:
        rows = c.execute(
            "SELECT t.id, r.status, r.outcome, r.error FROM task_runs r "
            "JOIN tasks t ON t.id=r.task_id "
            "WHERE r.started_at > (strftime('%s','now') - ?) "
            "AND (t.model_override='deepseek-v4.1-flash' OR t.model_override='opencode-go/deepseek-v4.1-flash') "
            "AND r.status IN ('failed','gave_up','spawn_failed','crashed') "
            "AND r.outcome NOT LIKE '%rate_limit%' ORDER BY r.started_at DESC LIMIT 10",
            (since_minutes * 60,)).fetchall()
        n = len(rows)
        if rows:
            snippet = str(rows[0]["id"]) + ": " + str(rows[0]["error"] or "")[:200]
    except Exception:
        pass
    c.close()
    return n, snippet

def scan_for_exhaustion(db_path, since_minutes=65):
    """Scan recent failed/blocked runs on a board DB for quota errors.
    Returns (found, snippet). Intentionally conservative: only trips on
    explicit quota/rate-limit text in error/summary fields."""
    try:
        c = sqlite3.connect(db_path); c.row_factory = sqlite3.Row
    except Exception:
        return False, ""
    hits = []
    try:
        for r in c.execute(
            "SELECT t.id, r.error, r.summary, r.outcome FROM task_runs r "
            "JOIN tasks t ON t.id=r.task_id "
            "WHERE r.status IN ('failed','blocked') AND r.started_at > "
            "(strftime('%s','now') - ?) ORDER BY r.started_at DESC LIMIT 30",
            (since_minutes * 60,)):
            blob = " ".join(str(r[k] or "") for k in ("error", "summary", "outcome"))
            if "deepseek" in blob.lower() and QUOTA_RE.search(blob):
                hits.append(f"{r['id']}: {blob[:220]}")
                break
            if QUOTA_RE.search(blob) and ("opencode" in blob.lower() or "provider" in blob.lower()):
                hits.append(f"{r['id']}: {blob[:220]}")
                break
    except Exception:
        pass
    c.close()
    return (bool(hits), hits[0] if hits else "")
