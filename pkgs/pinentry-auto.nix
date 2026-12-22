{
  lib,
  writeShellApplication,
  bash,
  coreutils,
  gnused,
  pinentry-tty,

  # The terminal a prompt gets its own window in. Only used when a graphical
  # session is there to put a window on; see the fallback below.
  terminal,
}:

writeShellApplication {
  name = "pinentry-auto";

  runtimeInputs = [
    coreutils
    gnused
    pinentry-tty
  ];

  # pinentry-tty draws on whatever tty it is told about and speaks Assuan on
  # its stdio, and those are two independent ends -- which is what makes a
  # window possible at all. The window is a pty holder and nothing else: the
  # pinentry process stays here, attached to the stdio gpg-agent handed us,
  # and is pointed at the new pty with --ttyname. Running pinentry *inside*
  # the terminal would put its protocol on the terminal's pty instead, where
  # gpg-agent cannot reach it.
  text = ''
    term=${lib.getExe terminal}

    fallback() {
      exec pinentry-tty "$@"
    }

    # Agents run as systemd user services with a minimal environment: no
    # WAYLAND_DISPLAY even inside the graphical session. Derive it from the
    # runtime dir (wayland-0, wayland-1, ...; skip the .lock files) so the
    # window path is reachable from yubikey-agent/gpg-agent too. Without
    # this the fallback pinentry-tty has no tty at all under an agent and
    # every prompt is cancelled ("agent refused operation" from ssh).
    if [ -z "''${WAYLAND_DISPLAY:-}" ] && [ -n "''${XDG_RUNTIME_DIR:-}" ]; then
      for sock in "$XDG_RUNTIME_DIR"/wayland-*; do
        case "$sock" in
          *.lock) continue ;;
        esac
        if [ -S "$sock" ]; then
          WAYLAND_DISPLAY=$(basename "$sock")
          export WAYLAND_DISPLAY
          break
        fi
      done
    fi

    # No graphical session -- a real tty, an ssh login, early boot. There is no
    # window to open, and the tty the caller is on is the only one there is.
    if [ -z "''${WAYLAND_DISPLAY:-}" ] && [ -z "''${DISPLAY:-}" ]; then
      fallback "$@"
    fi

    tmp=$(mktemp -d)
    term_pid=""
    cleanup() {
      if [ -n "$term_pid" ]; then
        kill "$term_pid" 2>/dev/null || true
      fi
      rm -rf "$tmp"
    }
    trap cleanup EXIT

    # Absolute paths so terminals launched from a minimal systemd user unit
    # PATH (e.g. yubikey-agent.service, which omits sh/bash) still exec cleanly.
    # The command goes in a script file, as ONE -e argument: ghostty's
    # single-instance path forwards the command line to the running instance
    # by joining argv with spaces and re-parsing, which mangles a -c script
    # containing redirects/semicolons (the window's sh then tries to execute
    # the redirect target: "/tmp/.../tty: Permission denied"). A script file
    # has no spaces or metacharacters to mangle, on either path.
    holder=$tmp/holder.sh
    {
      printf '#!%s\n' '${lib.getExe' bash "sh"}'
      printf '%s > %s\n' '${lib.getExe' coreutils "tty"}' "$tmp/tty"
      printf 'exec %s 2147483647\n' '${lib.getExe' coreutils "sleep"}'
    } > "$holder"
    chmod 0755 "$holder"
    "$term" -e "$holder" &
    term_pid=$!

    # Wall clock, not a handshake: the window reports its pty by writing the
    # file. If it never gets there, the prompt still has to happen, so drop
    # back to the calling tty rather than leaving gpg-agent hanging. The
    # launcher's own liveness is NOT proof: single-instance terminals
    # (ghostty) hand the window to the running instance and exit at once,
    # while the window is perfectly alive -- treating that as death made
    # every prompt fall back (and under an agent, fall back to nothing).
    # 60s, not 10s: under an agent (systemd service) the window can take
    # well over 10s to appear and exec the holder (fresh ghostty instance
    # GTK/font init, or a busy single-instance host). Timing out deleted
    # $tmp under the not-yet-started holder and fell back to a tty-less
    # pinentry-tty, which the agent sees as EOF. On timeout, kill the
    # launcher but leave $tmp: if the holder does start late, its redirect
    # still lands and the window survives as a harmless stray instead of
    # erroring; systemd-tmpfiles reaps the empty dir later.
    waited=0
    while [ ! -s "$tmp/tty" ]; do
      if [ "$waited" -ge 600 ]; then
        if [ -n "$term_pid" ]; then
          kill "$term_pid" 2>/dev/null || true
        fi
        trap - EXIT
        fallback "$@"
      fi
      sleep 0.1
      waited=$((waited + 1))
    done
    pts=$(cat "$tmp/tty")

    # gpg-agent passes the *client's* tty and TERM as Assuan OPTIONs after
    # start-up, which would override -T/-N, so rewrite those two lines in
    # flight. xterm-256color rather than the window's own $TERM: pinentry
    # looks the name up in the terminfo database it was built against, and a
    # terminal shipping its own entry (rio, ghostty) may not be in there.
    sed -u \
      -e "s|^OPTION ttyname=.*|OPTION ttyname=$pts|" \
      -e "s|^OPTION ttytype=.*|OPTION ttytype=xterm-256color|" \
      | pinentry-tty --ttyname "$pts" --ttytype xterm-256color "$@"
  '';

  meta = {
    description = "pinentry-tty in a terminal window of its own, falling back to the calling tty";
    license = lib.licenses.gpl3Plus;
    maintainers = [
      {
        name = "codebam";
        github = "codebam";
      }
    ];
    platforms = lib.platforms.unix;
    mainProgram = "pinentry-auto";
  };
}
