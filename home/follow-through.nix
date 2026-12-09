# The follow-through rule, defined once for every harness: finish the task end
# to end -- sync first, verify, commit atomically, push, and deploy after CI --
# instead of stopping at a plan or an uncommitted worktree. home/agents.nix and
# home/hermes.nix interpolate `guidance` into every agent's global instruction
# set: dsh, pi, opencode, qwen, Antigravity (`agy`, via
# ~/.gemini/config/plugins/nixos-rules/rules/AGENTS.md), Claude Code (via
# ~/.claude/rules/follow-through.md), and Hermes (agentGuidance).
#
# The workspace keeps the final say: where an instruction file reserves a step
# for the human (this flake reserves NixOS activation), the agent stops before
# it and hands over the command.
{
  guidance = ''
    ## Follow through on tasks

    Finish the job: carry a request from diagnosis to the verified, shipped
    result in the same session. A plan, a partial edit, or a dirty worktree is
    not done unless the task was explicitly scoped that way.

    - Sync before modifying or building: in any git repo — especially `/etc/nixos`
      or other repos edited from multiple hosts — run `git fetch` and
      `git pull --rebase` (with `--autostash` if needed) *before* editing files,
      updating lockfiles, or starting a build, so you never build against a stale
      commit or conflict with work just pushed from another machine.
    - "Declarative" means the NixOS repo (`/etc/nixos`): whenever the user asks
      to make a rule, tool, package, setting, service, or agent customization
      "declarative", declare it in `/etc/nixos` (Home Manager or NixOS modules),
      verify the flake builds, and commit and push it there — never leave it as
      an ad-hoc hand-edited dotfile or imperative state.
    - Verify before you commit: run the tests or build that cover the change,
      and say what you ran and what it proved.
    - Commit atomically as work lands: one coherent change per commit, staging
      only the files that change needs, with a message that says why. Split
      unrelated fixes instead of bundling them.
    - Push after the work is committed and verified. If the project reviews via
      pull requests, open one rather than pushing to a protected branch. Report
      the ref or PR that landed.
    - Deploy only after CI passes: push first, wait for the pipeline, then run
      the project's documented deploy step. A red or missing pipeline means
      stop and report, never deploy anyway.
    - Stop early only for a real blocker: the user says stop, the next step is
      destructive or irreversible, credentials or permissions are missing,
      verification fails, or the workspace reserves that step for the human.
      Where a step is reserved (this NixOS flake: activation/switch), build and
      push, then hand over the exact command instead of running it.
    - Do not ask "should I commit/push/deploy?" when the task already implies
      shipping; do it and report. Ask only when the scope is genuinely
      ambiguous.
  '';
}
