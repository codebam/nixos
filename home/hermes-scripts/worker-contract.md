## Publish the branch (required)

This host is thrown away when the session ends and the desktop cannot reach
it, so work lands only if the branch itself reaches origin.

- After the last commit on `@BRANCH@`, run
  `git push origin @BRANCH@` -- push again after every later commit.
- Rewrote `@BRANCH@` (rebased onto a newer main)? Then push it with
  `git push --force-with-lease origin @BRANCH@`,
  never a bare `--force`: that would overwrite a head someone else pushed.
- Never push `main`. The desktop's merge train is its only writer: a compute
  host that pushes main either races it or splits the line.
- No manual transfer step is needed: the desktop fetches `refs/heads/wt/*`
  into `refs/wtremote/*` on its next 10-minute tick and merges the newest
  copy of the branch.

## Follow-up Kanban cards (required)

Follow-up Kanban cards created via `kanban_create` may use the same provider
and model as the card you are working on:

- **Human-initiated card chains** may stay on `opencode` (or the same
  provider/model the human initiated the card with).
- **Automated card chains** (cron, `fix-balancer.py`, `merge-train.sh` —
  not initially initiated by a human) MUST pin `provider="deepseek"` and
  `model="deepseek-flash"` (never route automated cards onto coding-agent
  subscription accounts). If the 6h exhaustion flag
  `~/.hermes/cache/scratch/model-fallback.state` is fresh (mtime < 6h), pin
  `provider="nano-gpt"` and `model="deepseek/deepseek-v4-flash-latest"` instead.
