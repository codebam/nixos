# The follow-through rule, defined once for every harness: finish the task end
# to end -- verify, commit atomically, push, and deploy after CI -- instead of
# stopping at a plan or an uncommitted worktree. home/agents.nix interpolates
# `guidance` into the dsh, pi, opencode and qwen global instruction files.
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
