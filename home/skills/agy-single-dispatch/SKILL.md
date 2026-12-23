---
name: agy-single-dispatch
description: Use when dispatching one Kanban task to agy -p.
---

# Antigravity CLI (`agy -p`) Single-Call Dispatcher

Use this skill when a Kanban card needs to delegate **one discrete, self-contained task** to the Antigravity CLI (`agy -p`).

## Core Rules (Non-Negotiable)
- **One call per card:** Invoke `agy -p` exactly **once** per card execution. Never wrap it in a loop, multi-turn chain, or automatic retry.
- **No parallel bursts:** Never spawn concurrent `agy -p` calls from the same card or sub-agent. Acquire the shared `flock` lock non-blockingly so overlapping runs fail fast and yield back to the queue.
- **No proxying or credential rotation:** Invoke the local `~/.local/bin/agy` binary directly using the host's authenticated session. Never extract tokens, rotate accounts, or expose `agy` as a service.
- **Workspace isolation:** If the task modifies files, execute it inside a dedicated git branch or worktree so back-to-back cards cannot overwrite each other's changes.

## Execution Steps

1. **Gather minimal, self-contained context**
   - `agy -p` does not inherit Hermes conversation history.
   - Read only the files, diff, or error output explicitly referenced by the card.
   - Note the exact target working directory (ideally the card's isolated worktree).

2. **Build a bounded prompt**
   Write the prompt to `~/.hermes/cache/scratch/agy-prompt-<card_id>.txt` to avoid shell-escaping issues (prefer this scratch directory over `/tmp`). Include:
   - **Goal:** One clear objective.
   - **Scope:** Exact files or directories it may read/modify.
   - **Constraints:** Do not push, do not touch unrelated files, do not run long-lived daemons.
   - **Expected output:** Concise summary of changes made or findings.

3. **Run a single non-interactive call**
   ```bash
   SCRATCH="$HOME/.hermes/cache/scratch"
   LOCK="$SCRATCH/agy-dispatch.lock"
   PROMPT="$SCRATCH/agy-prompt-<card_id>.txt"
   OUT="$SCRATCH/agy-out-<card_id>.txt"

   cd "<isolated-worktree-path>"
   flock -n "$LOCK" "$HOME/.local/bin/agy" -p "$(cat "$PROMPT")" > "$OUT" 2>&1
   EXIT_CODE=$?
   rm -f "$PROMPT"
   ```

4. **Check outcome and report (fail fast, no retries)**
   - If `EXIT_CODE` is non-zero (including lock contention from `flock -n`), do **not** retry. Read `$OUT` and call `kanban_block` (with `kind="transient"` for lock contention, or `kind="capability"` / `needs_input` as appropriate) with the exit code and key error line.
   - If `EXIT_CODE` is `0`, inspect `git status --short` and `git diff --stat` (when in a repo), summarize the result from `$OUT`, and report via `kanban_complete` or `kanban_request_review` with `metadata` containing `exit_code`, `output_path`, and any `changed_files`.
