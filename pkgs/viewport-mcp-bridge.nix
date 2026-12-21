{
  lib,
  stdenvNoCC,
  bash,
  grim,
}:

stdenvNoCC.mkDerivation {
  pname = "viewport-mcp-bridge";
  version = "0.2.0";

  # No separate build: the bridge is `viewport mcp`, a long-lived stdio MCP
  # server that is a subcommand of the compositor binary. That is what makes
  # the existing /proc/<pid>/exe trust rule accept it on the control socket
  # without a new token or socket permission (docs/ipc.md § Control-socket
  # trust).
  dontUnpack = true;

  installPhase = ''
    runHook preInstall

    install -d -m 0755 "$out/bin"
    # The control socket trusts only the executable a running session started
    # from, so the launcher names the LIVE system path, never this package's
    # own store copy: `/run/current-system/sw/bin/viewport` is symlinked to the
    # same store binary the compositor is running. grim is the documented
    # screenshot fallback and is pinned in this closure; the bridge inherits
    # the session's XDG_RUNTIME_DIR/WAYLAND_DISPLAY at runtime.
    printf '#!%s\nexport PATH="%s:$PATH"\nexport MCP_VIEWPORT_GRIM=%s\n%s\nexec %s mcp "$@"\n' \
      ${lib.getExe bash} \
      ${lib.escapeShellArg "${bash}/bin"} \
      ${lib.escapeShellArg (lib.getExe grim)} \
      ${lib.escapeShellArg ''
        # Name the compositor deliberately: this launcher is usually spawned
        # by a harness with no WAYLAND_DISPLAY/VIEWPORT_SOCKET, so discovery
        # falls back to "newest socket" and peer-authenticates — which fails
        # even against the genuine compositor (same wrapped exe). Recovering
        # the display from the socket name takes the Named path instead.
        if [ -z "''${VIEWPORT_SOCKET:-}" ] && [ -z "''${WAYLAND_DISPLAY:-}" ]; then
          for s in "''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"/viewport-wayland-*.sock; do
            [ -S "$s" ] || continue
            d=$(basename "$s" .sock); d=''${d#viewport-}
            export WAYLAND_DISPLAY="$d"
            break
          done
        fi
      ''} \
      ${lib.escapeShellArg "/run/current-system/sw/bin/viewport"} \
      > "$out/bin/mcp-viewport"
    chmod +x "$out/bin/mcp-viewport"

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    ${lib.getExe bash} -n "$out/bin/mcp-viewport"
    grep -q "exec /run/current-system/sw/bin/viewport mcp" "$out/bin/mcp-viewport"
    grep -q 'MCP_VIEWPORT_GRIM=' "$out/bin/mcp-viewport"
    runHook postInstallCheck
  '';

  meta = {
    description = "Persistent stdio MCP bridge for Viewport (`viewport mcp`) on one control-socket connection";
    license = lib.licenses.gpl3Plus;
    platforms = lib.platforms.all;
  };
}
