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
        # DeepSeek via Voxtype's native openai backend. The built-in prompt
        # fixes punctuation/capitalization/spelling/recognition errors and
        # drops fillers without rewording; the previous dictation is passed as
        # context before typing. The key is read per request from the sops
        # secret file (never in config or the Nix store), and the original
        # transcript is typed on timeout/error. `deepseek-flash` was returned
        # by GET https://api.deepseek.com/models on 2026-12-18 (also
        # `deepseek-v4-pro`). Leave `prompt` unset to keep the built-in one.
        post_process = {
          backend = "openai";
          url = "https://api.deepseek.com/v1";
          model = "deepseek-flash";
          api_key_file = "/run/secrets/deepseek-api-key";
          timeout_ms = 30000;
          fallback_on_empty = true;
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
