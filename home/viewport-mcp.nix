# One registration for the Viewport computer-use MCP server, imported by
# home/agents.nix (qwen, opencode, pi) and home/hermes.nix so the server name,
# argv and standing guidance cannot drift between harnesses. dsh keeps its
# native `viewport` plugin instead; this is the bridge for the others.
#
# CUTOVER: argv defaults to the persistent `viewport mcp` bridge package
# (pkgs/viewport-mcp-bridge.nix), whose launcher execs the live system-path
# `viewport mcp` so the control socket's /proc/<pid>/exe trust accepts it.
#
# REVERT (one line): change `nodeServer ? false` below to `nodeServer ? true`.
# That flips `bridge` back to pkgs.mcp-viewport, the old Node server (still
# built by `nix build .#mcp-viewport` with its own installCheck). The server
# name, argv shape, timeout and importing harnesses stay identical; no other
# file changes. Equivalently, pass `nodeServer = true` at either import site
# (`home/agents.nix` / `home/hermes.nix`) for a per-host fallback.
{
  pkgs,
  nodeServer ? false,
}:

let
  name = "viewport";
  # The persistent `viewport mcp` bridge is the default: one control-socket
  # connection for the whole session instead of a `viewport msg` spawn per
  # message. The old Node transport stays buildable and selectable as the
  # one-cycle fallback via the one-line revert above; the server name and
  # argv shape are identical.
  bridge = if nodeServer then pkgs.mcp-viewport else pkgs.viewport-mcp-bridge;
  argv = [ "${bridge}/bin/mcp-viewport" ];
in
{
  inherit name argv;

  # A run_steps batch (up to 64 actions), a wait_for, or a long type stays well
  # inside the bridge's own per-message socket timeout; the client timeout is
  # kept generous for slow sessions rather than for per-character spawning.
  timeoutMs = 300000;

  guidance = ''
        ## Viewport desktop control (viewport MCP)

        The `viewport` MCP server drives the actual desktop this harness runs on,
        over one persistent control-socket connection (`viewport mcp`). The tool is
        named `viewport`: `mcp__viewport__viewport` in Qwen Code and pi,
        `viewport_viewport` in opencode (pi registers it through the lazy `mcp`
        proxy, so `mcp({ search: "viewport" })` first).

        Start with `capture`: one call returns a `snapshot_id`, the focused window
        id and an opaque per-window token (`sXXXXXXXX:ID`) for every mapped window,
        with the compositor's trusted rects and pids, plus each window's
        accessibility tree as indexed `elements` with per-element tokens
        (`sXXXXXXXX:ID:eN`) and `role`/`name`/`actions`/`value`/`text`. Pass
        `since: <snapshot_id>` on a later capture for a diff read (an unknown or
        expired snapshot is refused as `stale_snapshot`). A token from an earlier
        capture is refused as `stale_token`, so re-capture or take tokens from the
        `after_capture` a call returns.

        Act on a window's pixels by passing its `token` to `click` (at the window
        centre), `scroll`, `type`, `key` or `set_value`: that focuses the window
        and injects through the seat, reporting `path: foreground` and
        `verified: false`. Raw `x`/`y` is desktop layout pixels (`path: pixel`,
        also `verified: false`). Prefer the accessibility element rung when the
        window exposes one: pass `element` (an element token, or an index plus the
        window token) to `click`, `type` or `set_value` to act in the background
        on that widget (`path: ax`) without raising the window; `click` invokes the
        element's action, `type` inserts at the caret, and `set_value` writes the
        value/editable text. These report `verified: true` and
        `effect: confirmed` only after a fresh accessibility read-back proves the
        change; otherwise they stay `unverifiable`. A missing a11y bus or app
        degrades capture to `elements: []` plus a structured `code`
        (`a11y_unavailable` / `a11y_no_app`) and window tokens still work.

        Pass `capture_after: true` on an input action to get the after-state as a
        diff in the same result. Every action reports an honest `effect`:
        `confirmed` when after-capture proves focus/identity or AX read-back proves
        the change, `unverifiable` for injected input without that proof,
        `suspected_noop` when the expected focus change did not land. `wait_for`
        waits on view.focused/added/props with a timeout; `run_steps` batches up to
        64 actions, stops at the first failure and appends one trailing diff
        observe. `screenshot` is the documented grim fallback and returns image
        content; it spawns grim per image, while capture and actions stay on the
        one socket. A locked session refuses actions with `session_locked` instead
        of hanging.

        Its clicks, wheel turns and keystrokes land in the real session a person is
        sitting at: keep the user told what you are about to do to their screen,
        act in small steps, and re-capture to confirm. Coordinates are layout
        pixels of the whole desktop, (0, 0) at the capture's top-left corner. If
        no Viewport session is running the tool reports a structured error code;
        say so rather than reaching for another input path.
        Fallback: with `nodeServer = true` the Node `mcp-viewport` server (card 5:
    fused screenshot + window indices, hash-dedup, `capture_after`, window
    addressing, JSON verdicts) serves the same tool name; see pkgs/mcp-viewport.nix.
  '';
}
