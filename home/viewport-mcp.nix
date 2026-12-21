# One registration for the Viewport computer-use MCP server, imported by
# home/agents.nix (qwen, opencode, pi) so the server name, argv and standing
# guidance cannot drift between harnesses. dsh keeps its native `viewport`
# plugin instead; this is the bridge for the others.
{ pkgs }:

let
  name = "viewport";
  argv = [ "${pkgs.mcp-viewport}/bin/mcp-viewport" ];
in
{
  inherit name argv;

  # Typing is a batch of up to 4000 control messages; the server's own batch
  # budget caps at five minutes, so the client timeout has to reach that far.
  timeoutMs = 300000;

  guidance = ''
    ## Viewport desktop control (viewport MCP)

    The `viewport` MCP server drives the actual desktop this harness runs on.
    The tool is named `viewport`: `mcp__viewport__viewport` in Qwen Code and
    pi, `viewport_viewport` in opencode (pi registers it through the lazy
    `mcp` proxy, so `mcp({ search: "viewport" })` first).

    Its screenshots are the live screen and its clicks, wheel turns and
    keystrokes land in the real session a person is sitting at. Screenshot
    first: one fused `screenshot` call returns both the image and the indexed
    window list (`#1 id=.. title=.. app_id=.. @ bounds`). Identical frames are
    hash-deduplicated ("frame unchanged since capture N", fresh window indices,
    no image), so do not re-screenshot blindly; act in small steps and pass
    `capture_after: true` on an input action to get the after-state in the same
    result (skipped on failure, never faked). `click`, `scroll` and `drag` can
    address a window by index (`window: "#1"`) or id from the last capture
    instead of guessing coordinates; the window list is size-only today (no
    x/y from the compositor yet), so those clicks report themselves as
    approximate output-centre fallbacks. Coordinates are layout pixels of the
    whole desktop, (0, 0) at the screenshot's top-left corner. Every action
    ends with a JSON verdict line (`effect: unverifiable` for injected input,
    so re-capture to confirm; a refusal carries the client's code). If no
    Viewport session is running, the tool reports the client's own error; say
    so rather than reaching for another input path.
  '';
}
