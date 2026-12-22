{ pkgs, openrouterKeyFile }:
let
  emberStt = import ./ember-stt.nix { inherit pkgs; };
in
pkgs.writeShellApplication {
  name = "ember-dictate";
  runtimeInputs = with pkgs; [
    ffmpeg
    libnotify
    python3
    wl-clipboard
    wtype
    ydotool
  ];
  text = ''
    EMBER_STT=${emberStt}/bin/ember-stt
    OPENROUTER_KEY_FILE=${openrouterKeyFile}
    set -eu
    mode="''${1:-toggle}"
    state_dir="''${XDG_RUNTIME_DIR:-/tmp}"
    pidfile="$state_dir/ember-dictate.pid"
    wavfile="$state_dir/ember-dictate.wav"
    logfile="$state_dir/ember-dictate.log"
    # Keybind-spawned processes inherit the compositor environment, which
    # lacks OPENROUTER_API_KEY. Read the sops secret directly when unset.
    if [ -z "''${OPENROUTER_API_KEY:-}" ] && [ -r "$OPENROUTER_KEY_FILE" ]; then
      OPENROUTER_API_KEY=$(cat "$OPENROUTER_KEY_FILE")
      export OPENROUTER_API_KEY
    fi
    notify() { command -v notify-send >/dev/null 2>&1 && notify-send "$@" || true; }
    stop_recording() {
      pid=""
      [ -f "$pidfile" ] && pid=$(cat "$pidfile" 2>/dev/null || true)
      if [ -n "''${pid:-}" ] && kill -0 "$pid" 2>/dev/null; then
        kill -INT "$pid" 2>/dev/null || kill "$pid" 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.3; done
        kill -9 "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
      fi
      rm -f "$pidfile"
    }
    start_recording() {
      rm -f "$wavfile"
      # viewport spawns keybind children with SIGINT and SIGTERM blocked
      # (SigBlk: 0x4002). Unblock them before exec'ing ffmpeg so stop_recording
      # can flush and finalize the WAV instead of falling through to SIGKILL
      # and leaving a 0-byte capture.
      ${pkgs.python3}/bin/python3 -c 'import os,signal,sys; signal.pthread_sigmask(signal.SIG_UNBLOCK,{signal.SIGINT,signal.SIGTERM}); os.execv(sys.argv[1],sys.argv[1:])' \
        ${pkgs.ffmpeg}/bin/ffmpeg -y -v error -f pulse -i default -ac 1 -ar 16000 -c:a pcm_s16le "$wavfile" </dev/null 2>>"$logfile" &
      echo $! > "$pidfile"
      notify "Dictation" "Recording... run ember-dictate again to stop"
    }
    transcribe_and_type() {
      [ -s "$wavfile" ] || { notify "Dictation" "No audio captured"; return 0; }
      notify "Dictation" "Transcribing..."
      out=$(mktemp)
      if ${pkgs.ffmpeg}/bin/ffmpeg -y -v error -i "$wavfile" -vn -ac 1 -ar 16000 -c:a pcm_s16le "$wavfile.wav2" 2>/dev/null; then mv "$wavfile.wav2" "$wavfile"; fi
      if "$EMBER_STT" "$wavfile" "$out" meta/muse-ember-1.1 2>>"$logfile"; then
        text=$(cat "$out")
      else
        notify "Dictation" "Ember failed; see $logfile"
        text=""
      fi
      rm -f "$out"
      [ -n "''${text:-}" ] || return 0
      printf '%s' "$text" > "$state_dir/ember-dictate-last.txt"
      printf '%s' "$text" | ${pkgs.wl-clipboard}/bin/wl-copy || true
      if command -v ydotool >/dev/null 2>&1; then
        printf '%s' "$text" | ydotool type -f - 2>>"$logfile" || notify "Dictation" "Typing failed (ydotool); text is on the clipboard"
      elif [ -n "''${WAYLAND_DISPLAY:-}" ] && command -v wtype >/dev/null 2>&1; then
        wtype -- "$text" 2>>"$logfile" || notify "Dictation" "Typing failed (wtype); text is on the clipboard"
      else
        notify "Dictation" "No typer available; text is on the clipboard"
      fi
      notify "Dictation" "Done"
    }
    case "$mode" in
      toggle)
        if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile" 2>/dev/null)" 2>/dev/null; then
          stop_recording
          transcribe_and_type
        else
          rm -f "$pidfile"
          start_recording
        fi
        ;;
      start) start_recording ;;
      stop) stop_recording; transcribe_and_type ;;
      cancel) stop_recording; rm -f "$wavfile"; notify "Dictation" "Cancelled" ;;
      text)
        output_dir="''${2:?usage: ember-dictate text <wav-file>}"
        "$EMBER_STT" "$output_dir" "$state_dir/ember-dictate-direct.txt" meta/muse-ember-1.1
        cat "$state_dir/ember-dictate-direct.txt"
        ;;
      *) echo "usage: ember-dictate [toggle|start|stop|cancel|text <wav>]" >&2; exit 2 ;;
    esac
  '';
}
