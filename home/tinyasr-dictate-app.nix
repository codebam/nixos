{
  pkgs,
  tinyasr,
}:
pkgs.writeShellApplication {
  name = "tinyasr-dictate";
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
            TINYASR=${tinyasr}/bin/tinyasr
            set -eu
            mode="''${1:-toggle}"
            state_dir="''${XDG_RUNTIME_DIR:-/tmp}"
            pidfile="$state_dir/tinyasr-dictate.pid"
            lockfile="$state_dir/tinyasr-dictate.lock"
            logfile="$state_dir/tinyasr-dictate.log"
            rec_pid=""
            rec_start=""
            rec_pcm=""
            live_pid=""
            live_start=""
            stopfile=""
            outfile=""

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
              rec_pcm=""
              live_pid=""
              live_start=""
              stopfile=""
              outfile=""
              if [ -f "$pidfile" ]; then
                read -r rec_pid rec_start rec_pcm live_pid live_start stopfile outfile < "$pidfile" || true
              fi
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
            # Kill only the process identified by pid + starttime.
            kill_identity() {
              sig="$3"
              if is_recording "$1" "$2"; then
                kill -"$sig" "$1" 2>/dev/null || true
                for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
                  is_recording "$1" "$2" || break
                  sleep 0.2
                done
                if is_recording "$1" "$2"; then
                  kill -9 "$1" 2>/dev/null || true
                fi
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
              find "$state_dir" -maxdepth 1 -name 'tinyasr-dictate-rec-*' -mmin +120 -delete 2>/dev/null || true
              pcmfile=$(mktemp "$state_dir/tinyasr-dictate-rec-XXXXXX.pcm")
              readyfile="$pcmfile.ready"
              stop="$pcmfile.stop"
              out="$pcmfile.txt"
              # Background bash children inherit SIGINT=SIG_IGN and blocked signals.
              # Python restores SIG_DFL + unblocks SIGINT/SIGTERM, writes a ready
              # file, then execs ffmpeg. start waits for ready before publishing the
              # pidfile, so a stop issued immediately after start can never hit
              # SIG_IGN. Raw 16 kHz mono s16le PCM keeps the live transcriber able
              # to read the growing capture without a WAV header to rewrite.
              # -flush_packets 1: without it ffmpeg buffers the raw PCM in AVIO
              # until exit, so the live transcriber sees a zero-byte file until
              # the user stops recording and no partial text is typed.
              ${pkgs.python3}/bin/python3 -c 'import os,signal,sys; signal.signal(signal.SIGINT,signal.SIG_DFL); signal.signal(signal.SIGTERM,signal.SIG_DFL); signal.pthread_sigmask(signal.SIG_UNBLOCK,{signal.SIGINT,signal.SIGTERM}); open(sys.argv[1],"w").write("ready"); os.execv(sys.argv[2],sys.argv[2:])' \
                "$readyfile" ${pkgs.ffmpeg}/bin/ffmpeg -y -v error -f pulse -i default -ac 1 -ar 16000 -c:a pcm_s16le -f s16le -flush_packets 1 "$pcmfile" </dev/null >>"$logfile" 2>&1 9>&- &
              new_pid=$!
              for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80 81 82 83 84 85 86 87 88 89 90 91 92 93 94 95 96 97 98 99 100; do
                [ -f "$readyfile" ] && break
                sleep 0.01
              done
              info=$(proc_info "$new_pid")
              new_start="''${info#* }"
              # Live transcription: watches the growing PCM capture, types committed
              # partial words, and on stop transcribes the full capture and writes it
              # to $out.
              "$TINYASR" dictate-live "$pcmfile" "$out" "$stop" --language en >>"$logfile" 2>&1 9>&- &
              new_live_pid=$!
              live_info=$(proc_info "$new_live_pid")
              new_live_start="''${live_info#* }"
              printf '%s %s %s %s %s %s %s
    ' "$new_pid" "$new_start" "$pcmfile" "$new_live_pid" "$new_live_start" "$stop" "$out" > "$pidfile.tmp"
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
                rm -f "$pidfile" "$rec_pcm.ready"
                unlock_state
                return 0
              fi
              rm -f "$pidfile"
              unlock_state
              kill_identity "$rec_pid" "$rec_start" INT
              touch "$stopfile"
              # Wait for the live helper's final transcription (bounded).
              for _ in $(seq 1 300); do
                is_recording "$live_pid" "$live_start" || break
                sleep 0.1
              done
              if is_recording "$live_pid" "$live_start"; then
                kill_identity "$live_pid" "$live_start" TERM
                notify "Dictation" "Transcription timed out"
              fi
              text=""
              if [ -f "$outfile" ]; then
                text=$(cat "$outfile")
              fi
              rm -f "$rec_pcm" "$rec_pcm.ready" "$stopfile" "$outfile"
              [ -n "''${text:-}" ] || return 0
              printf '%s' "$text" > "$state_dir/tinyasr-dictate-last.txt"
              printf '%s' "$text" | ${pkgs.wl-clipboard}/bin/wl-copy || true
            }
            cancel_action() {
              lock_state
              read_pidfile
              rm -f "$pidfile"
              unlock_state
              kill_identity "$rec_pid" "$rec_start" INT
              kill_identity "$live_pid" "$live_start" TERM
              if [ -n "$rec_pcm" ]; then
                rm -f "$rec_pcm" "$rec_pcm.ready" "$stopfile" "$outfile"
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
            case "$mode" in
              toggle) toggle_action ;;
              start) start_recording ;;
              stop) stop_action ;;
              cancel) cancel_action ;;
              text)
                output_dir="''${2:?usage: tinyasr-dictate text <wav-file>}"
                "$TINYASR" transcribe "$output_dir"
                ;;
              *) echo "usage: tinyasr-dictate [toggle|start|stop|cancel|text <wav>]" >&2; exit 2 ;;
            esac
  '';
}
