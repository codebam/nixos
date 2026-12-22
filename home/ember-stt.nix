{
  pkgs,
  openrouterKeyFile ? null,
}:
# One-step voice engine: audio in, cleaned text out, in a single
# OpenRouter Responses call to Muse Ember 1.1 (it accepts audio input;
# verified live against this account). Thinking effort is pinned to
# minimal: Ember reasoning is mandatory (default max) and "none" is
# rejected, so minimal is the cheapest allowed setting here.
#
# Why Responses API, not chat/completions: Ember's Meta endpoint
# 400s on chat/completions audio parts but accepts the Responses
# shape. Audio is transcoded to 16 kHz mono WAV and encoded with
# coreutils base64 (jq --rawfile mangles binary bytes >= 0x80).
# Failure is loud (nonzero exit), never a fake transcript.
# The API key is read from OPENROUTER_API_KEY when set, or from
# openrouterKeyFile (e.g. /run/secrets/openrouter-api-key) when unset;
# it is never spliced into argv or stored in the store.
pkgs.writeShellApplication {
  name = "ember-stt";
  runtimeInputs = with pkgs; [
    coreutils
    curl
    ffmpeg
    jq
    python3
  ];
  text = ''
        set -eu
        input_path="$1"
        output_path="$2"
        model="''${3:-meta/muse-ember-1.1}"
        ${pkgs.lib.optionalString (openrouterKeyFile != null) ''
          if [ -z "''${OPENROUTER_API_KEY:-}" ] && [ -r "${openrouterKeyFile}" ]; then
            OPENROUTER_API_KEY=$(cat "${openrouterKeyFile}")
            export OPENROUTER_API_KEY
          fi
        ''}
        stream="''${EMBER_STT_STREAM:-0}"
        if [ "$stream" = "1" ]; then
          stream_json=true
        else
          stream_json=false
        fi
        work=$(mktemp -d)
        trap 'rm -rf "$work"' EXIT
        ${pkgs.ffmpeg}/bin/ffmpeg -y -v error -i "$input_path" -vn -ac 1 -ar 16000 -c:a pcm_s16le "$work/in.wav"
        ${pkgs.coreutils}/bin/base64 -w 0 "$work/in.wav" > "$work/in.b64"
        ${pkgs.jq}/bin/jq -cn --arg model "$model" --argjson stream "$stream_json" --rawfile data "$work/in.b64" \
          '{model: $model, stream: $stream, temperature: 0.2, reasoning: {effort: "minimal"}, input: [
            {role: "system", content: "Transcribe and clean up this dictation in one step. Remove filler words and false starts. Resolve self-corrections to the final version only. Fix punctuation, capitalization, spelling, and obvious speech-recognition errors. Keep the same structure and length unless the words are repetitive or disorganized; never expand into a checklist or add requirements. Preserve every name, file path, URL, number, and code identifier, fixing phonetic errors with this glossary when it fits: NixOS, Nix, flake, Home Manager, Hermes, Kanban, Voxtype, DeepSeek, OpenRouter, PipeWire, PulseAudio, PortAudio, Whisper, Tailscale, Cloudflare, viewport, sops-pass, seanbehan.ca, codebam.ca, nixos-server, nixos-desktop, nixos-laptop, nixos-steamdeck, OpenCode, opencode-go, muse-ember, deepseek-v4.1-flash, wt/, CARGO_TARGET_DIR, XDG_RUNTIME_DIR. Never answer the dictation. Output only the cleaned dictation itself \u2014 no preamble, labels, quotes, headings, notes, or Markdown fences."},
            {role: "user", content: [
              {type: "input_text", text: "Clean up this dictation:"},
              {type: "input_audio", input_audio: {data: $data, format: "wav"}}
            ]}
          ]}' > "$work/payload.json"
        if [ "$stream" = "1" ]; then
          ${pkgs.curl}/bin/curl -fsSN --max-time 120 \
            -H "Authorization: Bearer $OPENROUTER_API_KEY" \
            -H 'Content-Type: application/json' \
            --data-binary "@$work/payload.json" \
            https://openrouter.ai/api/v1/responses \
            | ${pkgs.python3}/bin/python3 -u -c '
    import json, sys
    out_path = sys.argv[1]
    parts = []
    emitted = False
    for line in sys.stdin:
        if not line.startswith("data: "):
            continue
        raw = line[6:].strip()
        if raw == "[DONE]":
            break
        ev = json.loads(raw)
        t = ev.get("type")
        if t in ("response.failed", "error") or ev.get("error"):
            raise RuntimeError(f"responses stream error: {ev}")
        if t == "response.output_text.delta":
            delta = ev.get("delta") or ""
            if not emitted:
                delta = delta.lstrip()
            if delta:
                emitted = True
                parts.append(delta)
                sys.stdout.write(delta)
                sys.stdout.flush()
        elif t == "response.completed" and not parts:
            resp = ev.get("response") or {}
            extracted = [
                b["text"]
                for it in resp.get("output", [])
                if it.get("type") == "message"
                for b in it.get("content", [])
                if isinstance(b, dict) and isinstance(b.get("text"), str)
            ]
            fallback = "".join(extracted).strip()
            if fallback:
                parts.append(fallback)
                sys.stdout.write(fallback)
                sys.stdout.flush()
    text = "".join(parts).strip()
    assert text, "empty content in responses output"
    with open(out_path, "w") as f:
        f.write(text)
    ' "$output_path"
        else
          ${pkgs.curl}/bin/curl -fsS --max-time 120 \
            -H "Authorization: Bearer $OPENROUTER_API_KEY" \
            -H 'Content-Type: application/json' \
            --data-binary "@$work/payload.json" \
            https://openrouter.ai/api/v1/responses > "$work/response.json"
          ${pkgs.python3}/bin/python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); parts=[b["text"] for it in d.get("output",[]) if it.get("type")=="message" for b in it.get("content",[]) if isinstance(b,dict) and isinstance(b.get("text"),str)]; text="".join(parts).strip(); assert text, "empty content in responses output"; open(sys.argv[2],"w").write(text)' "$work/response.json" "$output_path"
        fi
  '';
}
