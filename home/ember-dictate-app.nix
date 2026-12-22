{
  pkgs,
  emberStt,
  openrouterKeyFile,
}:
pkgs.writeShellApplication {
  name = "ember-dictate";
  runtimeInputs = with pkgs; [
    coreutils
    ffmpeg
    findutils
    gnugrep
    libnotify
    python3
    util-linux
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
        lockfile="$state_dir/ember-dictate.lock"
        logfile="$state_dir/ember-dictate.log"
        rec_pid=""
        rec_start=""
        rec_wav=""
        # Keybind-spawned processes inherit the compositor environment, which
        # lacks OPENROUTER_API_KEY. Read the sops secret directly when unset.
        if [ -z "''${OPENROUTER_API_KEY:-}" ] && [ -r "$OPENROUTER_KEY_FILE" ]; then
          OPENROUTER_API_KEY=$(cat "$OPENROUTER_KEY_FILE")
          export OPENROUTER_API_KEY
        fi
        notify() { command -v notify-send >/dev/null 2>&1 && notify-send "$@" || true; }

        lock_state() {
          exec 9>"$lockfile"
          flock -x 9
        }
        unlock_state() {
          flock -u 9 2>/dev/null || true
          exec 9>&-
        }
        read_pidfile() {
          rec_pid=""
          rec_start=""
          rec_wav=""
          if [ -f "$pidfile" ]; then
            read -r rec_pid rec_start rec_wav < "$pidfile" || true
          fi
          rec_pid="''${rec_pid:-}"
          rec_start="''${rec_start:-}"
          rec_wav="''${rec_wav:-}"
        }
        # Echo "<state> <starttime>" from /proc/<pid>/stat (or a single space if
        # the process is gone). starttime never changes after fork, so pid +
        # starttime identifies the exact process with no exec-window or PID-reuse
        # ambiguity.
        proc_info() {
          if [ -n "$1" ] && [ -r "/proc/$1/stat" ]; then
            s=$(cat "/proc/$1/stat" 2>/dev/null || true)
            if [ -n "$s" ]; then
              r="''${s##*) }"
              st="''${r%% *}"
              i=0
              while [ "$i" -lt 19 ]; do
                r="''${r#* }"
                i=$((i + 1))
              done
              printf '%s %s' "$st" "''${r%% *}"
              return 0
            fi
          fi
          printf ' '
        }
        is_recording() {
          pid_check="$1"
          start_check="$2"
          [ -n "$pid_check" ] && [ -n "$start_check" ] || return 1
          info=$(proc_info "$pid_check")
          pstate="''${info%% *}"
          pstart="''${info#* }"
          case "$pstate" in S|R|D|T|t|I) ;; *) return 1 ;; esac
          [ -n "$pstart" ] && [ "$pstart" = "$start_check" ]
        }
        # Kill only the recorder belonging to the current pidfile session.
        kill_current_recording() {
          if is_recording "$rec_pid" "$rec_start"; then
            kill -INT "$rec_pid" 2>/dev/null || true
            for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
              is_recording "$rec_pid" "$rec_start" || break
              sleep 0.2
            done
            if is_recording "$rec_pid" "$rec_start"; then
              kill -9 "$rec_pid" 2>/dev/null || true
            fi
            wait "$rec_pid" 2>/dev/null || true
          fi
        }
        # Idempotent start: a no-op while a recording is already running.
        start_recording() {
          lock_state
          read_pidfile
          if is_recording "$rec_pid" "$rec_start"; then
            unlock_state
            return 0
          fi
          rm -f "$pidfile"
          # Sweep only captures old enough that no live transcriber reads them.
          find "$state_dir" -maxdepth 1 -name 'ember-dictate-rec-*.wav*' -mmin +120 -delete 2>/dev/null || true
          wavfile=$(mktemp "$state_dir/ember-dictate-rec-XXXXXX.wav")
          readyfile="$wavfile.ready"
          # Background bash children inherit SIGINT=SIG_IGN and blocked signals.
          # Python restores SIG_DFL + unblocks SIGINT/SIGTERM, writes a ready file,
          # then execs ffmpeg. start waits for ready before publishing the pidfile,
          # so a stop issued immediately after start can never hit SIG_IGN.
          ${pkgs.python3}/bin/python3 -c 'import os,signal,sys; signal.signal(signal.SIGINT,signal.SIG_DFL); signal.signal(signal.SIGTERM,signal.SIG_DFL); signal.pthread_sigmask(signal.SIG_UNBLOCK,{signal.SIGINT,signal.SIGTERM}); open(sys.argv[1],"w").write("ready"); os.execv(sys.argv[2],sys.argv[2:])' \
            "$readyfile" ${pkgs.ffmpeg}/bin/ffmpeg -y -v error -f pulse -i default -ac 1 -ar 16000 -c:a pcm_s16le "$wavfile" </dev/null >>"$logfile" 2>&1 9>&- &
          new_pid=$!
          for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80 81 82 83 84 85 86 87 88 89 90 91 92 93 94 95 96 97 98 99 100; do
            [ -f "$readyfile" ] && break
            sleep 0.01
          done
          info=$(proc_info "$new_pid")
          new_start="''${info#* }"
          printf '%s %s %s\n' "$new_pid" "$new_start" "$wavfile" > "$pidfile.tmp"
          mv -f "$pidfile.tmp" "$pidfile"
          unlock_state
          notify "Dictation" "Recording..."
        }
        # Idempotent stop: a no-op when nothing is recording, so stray releases
        # never re-transcribe or re-type an earlier clip.
        stop_action() {
          lock_state
          read_pidfile
          if ! is_recording "$rec_pid" "$rec_start"; then
            rm -f "$pidfile" "$rec_wav.ready"
            unlock_state
            return 0
          fi
          rm -f "$pidfile"
          unlock_state
          kill_current_recording
          transcribe_and_type "$rec_wav"
          rm -f "$rec_wav" "$rec_wav.wav2" "$rec_wav.ready"
        }
        cancel_action() {
          lock_state
          read_pidfile
          rm -f "$pidfile"
          unlock_state
          kill_current_recording
          if [ -n "$rec_wav" ]; then
            rm -f "$rec_wav" "$rec_wav.wav2" "$rec_wav.ready"
          fi
          notify "Dictation" "Cancelled"
        }
        toggle_action() {
          lock_state
          read_pidfile
          is_active=false
          if is_recording "$rec_pid" "$rec_start"; then
            is_active=true
          fi
          unlock_state
          if [ "$is_active" = true ]; then
            stop_action
          else
            start_recording
          fi
        }
        transcribe_and_type() {
          wavfile="$1"
          [ -s "$wavfile" ] || { notify "Dictation" "No audio captured"; return 0; }
          notify "Dictation" "Transcribing..."
          out=$(mktemp)
          if ${pkgs.ffmpeg}/bin/ffmpeg -y -v error -i "$wavfile" -vn -ac 1 -ar 16000 -c:a pcm_s16le "$wavfile.wav2" 2>/dev/null; then mv "$wavfile.wav2" "$wavfile"; fi
          # Stream OpenRouter SSE deltas straight into the typer so long dictations
          # start appearing on the first token while $out collects the full text
          # for clipboard/last-transcript saving. Prefer wtype on Wayland (instant
          # native keysyms + Unicode); fall back to ydotool with minimal delays
          # (default -d 20 -H 20 is 40ms/key, 80ms for shifted chars).
          if {
            EMBER_STT_STREAM=1 "$EMBER_STT" "$wavfile" "$out" meta/muse-ember-1.1 \
              | ${pkgs.python3}/bin/python3 -u -c '
    import codecs, os, shutil, subprocess
    use_wtype = bool(os.environ.get("WAYLAND_DISPLAY")) and shutil.which("wtype") is not None
    has_ydotool = shutil.which("ydotool") is not None
    notified = False
    def notify(msg):
        global notified
        if notified:
            return
        notified = True
        n = shutil.which("notify-send")
        if n:
            subprocess.run([n, "Dictation", msg], check=False)
    def type_chunk(chunk):
        global use_wtype
        if not chunk:
            return
        data = chunk.encode("utf-8")
        if use_wtype:
            r = subprocess.run(["wtype", "-"], input=data, check=False)
            if r.returncode == 0:
                return
            use_wtype = False
        if has_ydotool:
            r = subprocess.run(["ydotool", "type", "-d", "1", "-H", "1", "-f", "-"], input=data, check=False)
            if r.returncode == 0:
                return
            notify("Typing failed (ydotool); text is on the clipboard")
        else:
            notify("No typer available; text is on the clipboard")
    decoder = codecs.getincrementaldecoder("utf-8")()
    while True:
        raw = os.read(0, 4096)
        if not raw:
            break
        type_chunk(decoder.decode(raw, final=False))
    type_chunk(decoder.decode(b"", final=True))
    '
          } 2>>"$logfile"; then
            text=$(cat "$out")
          else
            notify "Dictation" "Ember failed; see $logfile"
            text=""
          fi
          rm -f "$out"
          [ -n "''${text:-}" ] || return 0
          printf '%s' "$text" > "$state_dir/ember-dictate-last.txt"
          printf '%s' "$text" | ${pkgs.wl-clipboard}/bin/wl-copy || true
          notify "Dictation" "Done"
        }
        case "$mode" in
          toggle) toggle_action ;;
          start) start_recording ;;
          stop) stop_action ;;
          cancel) cancel_action ;;
          text)
            output_dir="''${2:?usage: ember-dictate text <wav-file>}"
            "$EMBER_STT" "$output_dir" "$state_dir/ember-dictate-direct.txt" meta/muse-ember-1.1
            cat "$state_dir/ember-dictate-direct.txt"
            ;;
          *) echo "usage: ember-dictate [toggle|start|stop|cancel|text <wav>]" >&2; exit 2 ;;
        esac
  '';
}
