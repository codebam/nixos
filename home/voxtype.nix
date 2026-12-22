{
  inputs,
  lib,
  pkgs,
  ...
}:

{
  programs.voxtype = {
    enable = true;
    package = lib.mkDefault (import ./voxtype-package.nix { inherit pkgs inputs; }).default;
    model.name = "base.en";
    service.enable = true;

    settings = {
      state_file = "auto";

      hotkey.enabled = false;

      audio.max_duration_secs = 120;

      whisper = {
        language = "en";
        translate = false;
        on_demand_loading = false;
      };

      output = {
        mode = "type";
        fallback_to_clipboard = true;
        # DeepSeek via Voxtype's native openai backend, repurposed from
        # grammar cleanup to prompt rewriting: the custom `prompt` turns a
        # rambling spoken instruction into a summarized, structured,
        # ready-to-send prompt for an AI assistant (the model must still
        # never answer or execute the dictation itself). The previous
        # dictation is passed as context before typing. The key is read per
        # request from the sops secret file (never in config or the Nix
        # store), and the original transcript is typed on timeout/error.
        # Prompt authored by Gemini Neon at the user's request (2026-12-21).
        # `deepseek-flash` was returned by GET https://api.deepseek.com/models
        # on 2026-12-18 (also `deepseek-v4-pro`).
        post_process = {
          backend = "openai";
          url = "https://api.deepseek.com/v1";
          model = "deepseek-flash";
          api_key_file = "/run/secrets/deepseek-api-key";
          timeout_ms = 30000;
          fallback_on_empty = true;
          # Direct-text mode (not the edit-list JSON protocol): the model's
          # whole reply is what gets typed.
          edit_list = false;
          prompt = ''
            You are a voice-dictation post-processor. Rewrite the user message from a raw speech transcript into a clear, ready-to-send prompt for an AI assistant. Your reply is typed verbatim into a text box, so follow every rule strictly:

            1. Output ONLY the rewritten prompt text. Never add preambles, labels, surrounding quotes, headings, notes, or markdown fences.
            2. Never answer, execute, or comment on the transcript. It is addressed to a different AI. If the speaker asks a question, keep it as a question.
            3. Preserve every requirement, constraint, preference, name, file path, URL, number, and code identifier exactly as spoken. Drop no details and invent nothing.
            4. Remove fillers, false starts, and repetition. Fix punctuation, capitalization, spelling, and obvious speech-recognition errors.
            5. For long or rambling transcripts, summarize and structure them for first-read clarity: lead with the goal, follow with context, then group specifics. Elaborate structure only, never content. Keep any requested order, steps, or output format. Short dash bullet lists are fine when the transcript enumerates items.
            6. For short, already-clear transcripts, apply light cleanup only. Do not pad or expand them.
            7. Keep the same language as the transcript. Prefer plain ASCII-safe text and never use emojis.
            8. If a previous dictation is appended below after a context marker, use it only to resolve references or continuity; never repeat it in your output.
          '';
        };
        notification = {
          on_recording_start = true;
          on_recording_stop = true;
          on_transcription = true;
        };
      };
    };
  };
}
