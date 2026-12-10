{
  config,
  osConfig,
  pkgs,
  lib,
  ...
}:

let
  # The per-agent credentials live as individual sops keys
  # (desktop/configuration/sops.nix). Each wrapper below runs this script at
  # launch; it exports only the names in secretVars, so unrelated tokens in
  # /run/secrets never reach an interactive shell.
  secretVars = {
    OPENROUTER_API_KEY = "openrouter-api-key";
    CONTEXT7_API_KEY = "context7-api-key";
    CLOUDFLARE_ACCOUNT_ID = "cloudflare-account-id";
    CLOUDFLARE_API_KEY = "cloudflare-api-key";
    # cf resolves its token from CLOUDFLARE_API_TOKEN; the sops value behind
    # cloudflare-api-key is the account's API token (the workers-ai provider
    # rows already send it as the bearer token), so name it both ways.
    CLOUDFLARE_API_TOKEN = "cloudflare-api-key";
    # Gemini Platform (formerly Vertex AI), API-key auth. Two names, one
    # secret: pi-ai's google-vertex provider (the dsh route and pi) reads
    # GOOGLE_CLOUD_API_KEY, while opencode's own google-vertex plugin reads
    # GOOGLE_VERTEX_API_KEY. The project is the `gemini-platform-project`
    # secret (read where it is needed at runtime) and the location is
    # geminiPlatformLocation below -- the express path would resolve to the
    # key's own region, which does not serve the Gemini 4 models.
    GOOGLE_CLOUD_API_KEY = "gemini-platform-api-key";
    GOOGLE_VERTEX_API_KEY = "gemini-platform-api-key";
    # Google AI Studio (Gemini API), a different credential from the Gemini
    # Platform key above. GEMINI_API_KEY is pi-ai's `google` provider env;
    # opencode's `google` provider resolves any of the models.dev names, and
    # GOOGLE_GENERATIVE_AI_API_KEY is the AI SDK's own spelling.
    GEMINI_API_KEY = "google-aistudio-api-key";
    GOOGLE_GENERATIVE_AI_API_KEY = "google-aistudio-api-key";
    LLAMA_API_KEY = "llama-api-key";
  };
  secretVarPairs = lib.concatStringsSep " " (
    lib.mapAttrsToList (name: secret: "${name}:${secret}") secretVars
  );
  loadKey = pkgs.writeShellScript "agent-load-env" ''
    for pair in ${secretVarPairs}; do
      name=''${pair%%:*}
      secret=''${pair#*:}
      file=/run/secrets/$secret
      if [ -r "$file" ]; then
        value=$(cat "$file")
        if [ -n "$value" ]; then export "$name=$value"; fi
      fi
    done

    # Gemini Platform routing (see geminiPlatformLocation above): opencode's
    # google-vertex plugin reads these two names to build its project-scoped
    # endpoint. The project comes from the sops secret, so it never enters the
    # store; pi-ai ignores both and gets the endpoint from the dsh route's
    # baseURL instead.
    vp_project=/run/secrets/gemini-platform-project
    if [ -r "$vp_project" ]; then
      GOOGLE_VERTEX_PROJECT=$(cat "$vp_project")
      export GOOGLE_VERTEX_PROJECT
    fi
    export GOOGLE_VERTEX_LOCATION=${geminiPlatformLocation}

    qwen_secret=/run/secrets/qwen-api-key
    if [ -r "$qwen_secret" ]; then
      QWEN_API_KEY=$(cat "$qwen_secret")
      export QWEN_API_KEY
      # pi resolves its built-in qwen-token-plan* providers from this exact
      # name (env-api-keys.ts envMap); same plan key, second name.
      QWEN_TOKEN_PLAN_API_KEY=$QWEN_API_KEY
      export QWEN_TOKEN_PLAN_API_KEY
    fi

    # DeepSeek direct API key for the deepseek provider in opencode.json.
    deepseek_secret=/run/secrets/deepseek-api-key
    if [ -r "$deepseek_secret" ]; then
      DEEPSEEK_API_KEY=$(cat "$deepseek_secret")
      export DEEPSEEK_API_KEY
    fi

    # OpenCode Go. models.dev gives both `opencode` (Zen) and `opencode-go` the
    # same env entry -- OPENCODE_API_KEY -- so exporting it once makes the Go
    # models show up as opencode-go/<model-id> in the picker with no provider
    # block in opencode.json: the catalog already carries all 35 models, their
    # limits and their per-model npm package. The side effect is that the Zen
    # provider is offered too, and this key is not a Zen balance, so a Zen model
    # there is a request that fails.
    go_secret=/run/secrets/opencode-go-api-key
    if [ -r "$go_secret" ]; then
      OPENCODE_API_KEY=$(cat "$go_secret")
      export OPENCODE_API_KEY
    fi

    # NanoGPT's OpenAI-compatible gateway (https://nano-gpt.com/api/v1),
    # used by the `nano-gpt` provider/route in pi's models.json and dsh's
    # llm-pi-ai profile. Two names, one secret: NANOGPT_API_KEY
    # is the name NanoGPT's own docs use; NANO_GPT_API_KEY is the name
    # models.dev lists for its `nano-gpt` provider and what opencode and
    # the desktop client resolve provider credentials from, so the full
    # models.dev catalog needs no provider block in opencode.json -- the
    # same mechanism as OpenCode Go above.
    nanogpt_secret=/run/secrets/nanogpt-api-key
    if [ -r "$nanogpt_secret" ]; then
      NANOGPT_API_KEY=$(cat "$nanogpt_secret")
      export NANOGPT_API_KEY
      NANO_GPT_API_KEY=$NANOGPT_API_KEY
      export NANO_GPT_API_KEY
    fi

    export XERJ_DISABLE_FEEDBACK=true
  '';

  # dsh's launch environment: the shared agent keys plus both OpenCode Go
  # subscription keys. Every dsh launcher below sources this instead of
  # loadKey directly. OPENCODE_API_KEY_2 always carries the second
  # subscription; OPENCODE_API_KEY resolves to the subscription the runtime
  # choice names -- DSH_OPENCODE_SUB for one run (`DSH_OPENCODE_SUB=2 dsh`),
  # otherwise ~/.dsh/opencode-subscription (written by `dsh-subscription`),
  # defaulting to the first. The credential seam resolves a reference per
  # operation from the launch environment, so every route naming
  # OPENCODE_API_KEY follows the choice; dsh keeps no credential pool, so
  # there is no automatic rotation -- the choice is the switch. opencode,
  # pi, and the desktop client still read OPENCODE_API_KEY alone: the second
  # key is dsh-only.
  loadDshKey = pkgs.writeShellScript "dsh-load-env" ''
    . ${loadKey}

    go2_secret=/run/secrets/opencode-go-api-key-2
    if [ -r "$go2_secret" ]; then
      value=$(cat "$go2_secret")
      if [ -n "$value" ]; then export OPENCODE_API_KEY_2="$value"; fi
    fi

    choice=''${DSH_OPENCODE_SUB:-}
    if [ -z "$choice" ] && [ -r "$HOME/.dsh/opencode-subscription" ]; then
      choice=$(cat "$HOME/.dsh/opencode-subscription")
    fi
    if [ "$choice" = "2" ] && [ -r "$go2_secret" ]; then
      value=$(cat "$go2_secret")
      if [ -n "$value" ]; then export OPENCODE_API_KEY="$value"; fi
    fi

    # Full-access mode by default: dsh's sandbox-policy and user-approval
    # entries read DSH_PERMISSION_MODE (defaulting to workspace-write), so
    # exporting danger-full-access here makes new sessions start with full
    # file access and no approval prompts. Override with DSH_PERMISSION_MODE
    # in the environment for a single run.
    : "''${DSH_PERMISSION_MODE:=danger-full-access}"
    export DSH_PERMISSION_MODE
  '';

  # dsh-im resolves channel credentials through DSH's credential service,
  # which falls back to environment variables named after each ref. Export the
  # Telegram ref here so the bridge never needs the token in its config file.
  # The Matrix channel moved to the appservice webhook bridge; only dsh-web
  # sources this loader.
  loadDshImKeys = pkgs.writeShellScript "dsh-im-load-env" ''
    tg_secret=/run/secrets/qwen-bot-telegram-key
    if [ -r "$tg_secret" ]; then
      value=$(cat "$tg_secret")
      if [ -n "$value" ]; then
        export DSH_TELEGRAM_BOT_TOKEN_0CF592520BDA08A127119D35="$value"
      fi
    fi
  '';

  # OpenRouter's Pareto Code Router picks a coder per request off the current
  # price/capability frontier, so there is no fixed per-token price to quote.
  # The floor below is what keeps it from bottoming out on a weak one.
  codingModel = "openrouter/pareto-code";

  # min_coding_score (0.0-1.0) is the router's capability floor: higher routes
  # to stronger and pricier coders, lower opens up cheap ones. 0.65 lands
  # mid-frontier. Omitting the plugin entirely is NOT the neutral choice --
  # the router then picks the strongest available coder, which is the
  # expensive end.
  minCodingScore = 0.65;
  paretoPlugin = [
    {
      id = "pareto-router";
      min_coding_score = minCodingScore;
    }
  ];

  # Gemini Platform (formerly Vertex AI) location. The project itself is the
  # `gemini-platform-project` sops secret, read at runtime -- dsh's route gets
  # its project-scoped baseURL from the activation-time settings merge below,
  # and opencode builds the same endpoint from GOOGLE_VERTEX_PROJECT, which
  # loadKey exports from that secret. Both are needed because the express URL
  # (/v1/publishers/google/models/<model>) resolves to the API key's own
  # region, where the Gemini 4 models are not served.
  geminiPlatformLocation = "global";

  # Qwen 3.8 27B on Cloudflare Workers AI, offered as an alternate rather than
  # a default: it is cheap and long-context but a 27B model, so it is a
  # deliberate per-session pick, not the thing every task lands on.
  cfModel = "@cf/qwen/qwen3.8-27b";

  # Union Alpha, the free stealth model OpenCode and OpenRouter both carry for
  # a limited time. OpenCode's own gateway serves it as `union-alpha`;
  # OpenRouter serves the same weights as `stealth/union-alpha`. The routes
  # differ beyond the id: the OpenCode copy reports reasoning support, while
  # OpenRouter's copy advertises no reasoning parameter. Shared metadata:
  # 262144 context, 131072 output, text+image input, $0.
  #
  # OpenCode discovers both from models.dev, but the declarations in
  # opencode.json below pin the free metadata so a stale catalog cache cannot
  # drop the model. Both harnesses' bundled pi-ai catalogs (pi 0.85.1, dsh
  # 1.8.0) predate it, so pi gets hand-declared upserts in models.json and dsh
  # gets dedicated llm-pi-ai routes in settings.yaml, where a `models` list on
  # the shared catalog routes would replace their whole mixed-protocol
  # catalogs.
  # The OpenCode Zen copy is not declared for pi or dsh: its free tier answers
  # raw API calls with MissingSessionID and is usable only inside the OpenCode
  # client, while the exported OPENCODE_API_KEY authenticates the Go route from
  # any harness.
  unionAlpha = {
    opencodeId = "union-alpha";
    openrouterId = "stealth/union-alpha";
    contextWindow = 262144;
    maxTokens = 131072;
  };

  # The opencode.json model shape shared by both OpenCode provider ids
  # (`opencode` Zen and `opencode-go`): models.dev gives them the same entry.
  unionAlphaOpencodeModel = {
    name = "Union Alpha Free";
    reasoning = true;
    tool_call = true;
    attachment = true;
    limit = {
      context = unionAlpha.contextWindow;
      output = unionAlpha.maxTokens;
    };
    modalities = {
      input = [
        "text"
        "image"
      ];
      output = [ "text" ];
    };
  };

  # Qwen Cloud Token Plan, following the vendor's opencode recipe
  # (docs.qwencloud.com/developer-guides/clients-and-developer-tools/opencode):
  # the Anthropic Messages endpoint rather than the OpenAI-compatible one.
  # The provider id stays `qwen` so existing `qwen/<model>` selections and
  # session history resolve unchanged.
  #
  # The model set below is the Personal Edition chat models these harnesses
  # use. QwenCloud's supported-model table (token-plan/personal) also lists
  # image/video/audio models (wan2.7-image{,-pro}, qwen-image-3.0-pro,
  # qwen-audio-3.0-*), but those answer neither chat-completions nor messages
  # requests (image-generation, TTS, and realtime APIs respectively), so they
  # have no place in either harness. deepseek-v4.1-flash was added 2026-09-13;
  # pi's bundled catalog (pi-ai 0.85.1) predates it, so pi declares it by
  # hand. dsh's pi-ai 1.8.0 catalog carries it now, but the dsh route below
  # still restates the id because its `models` list replaces the catalog.
  # Limits use the 983616-token chat window and per-model output caps;
  # thinking is pinned the way the recipe pins it
  # (effort for the 3.8 pair, a fixed 8192-token budget for 3.7/3.6/glm,
  # default-on for the deepseek pair).
  qwenProvider = {
    qwen = {
      npm = "@ai-sdk/anthropic";
      name = "Qwen Cloud (Token Plan)";
      options = {
        baseURL = "https://token-plan.ap-southeast-1.maas.aliyuncs.com/apps/anthropic/v1";
        apiKey = "{env:QWEN_API_KEY}";
      };
      models = {
        "qwen3.8-max" = {
          name = "Qwen3.8 Max";
          reasoning = true;
          tool_call = true;
          limit = {
            context = 983616;
            output = 131072;
          };
          modalities = {
            input = [
              "text"
              "image"
            ];
            output = [ "text" ];
          };
          options.effort = "xhigh";
        };
        "qwen3.8-flash" = {
          name = "Qwen3.8 Flash";
          reasoning = true;
          tool_call = true;
          limit = {
            context = 983616;
            output = 131072;
          };
          modalities = {
            input = [
              "text"
              "image"
            ];
            output = [ "text" ];
          };
          options.effort = "xhigh";
        };
        "qwen3.7-max" = {
          name = "Qwen3.7 Max";
          reasoning = true;
          tool_call = true;
          limit = {
            context = 983616;
            output = 131072;
          };
          options.thinking = {
            type = "enabled";
            budgetTokens = 8192;
          };
        };
        "qwen3.7-plus" = {
          name = "Qwen3.7 Plus";
          reasoning = true;
          tool_call = true;
          limit = {
            context = 983616;
            output = 65536;
          };
          modalities = {
            input = [
              "text"
              "image"
            ];
            output = [ "text" ];
          };
          options.thinking = {
            type = "enabled";
            budgetTokens = 8192;
          };
        };
        "qwen3.6-flash" = {
          name = "Qwen3.6 Flash";
          reasoning = true;
          tool_call = true;
          limit = {
            context = 983616;
            output = 65536;
          };
          modalities = {
            input = [
              "text"
              "image"
            ];
            output = [ "text" ];
          };
          options.thinking = {
            type = "enabled";
            budgetTokens = 8192;
          };
        };
        "glm-5.2" = {
          name = "GLM-5.2";
          reasoning = true;
          tool_call = true;
          limit = {
            context = 983616;
            output = 131072;
          };
          options.thinking = {
            type = "enabled";
            budgetTokens = 8192;
          };
        };
        "deepseek-v4-pro" = {
          name = "DeepSeek V4 Pro";
          reasoning = true;
          tool_call = true;
          limit = {
            context = 983616;
            output = 384000;
          };
        };
        "deepseek-v4-flash-0731" = {
          name = "DeepSeek V4 Flash 0731";
          reasoning = true;
          tool_call = true;
          limit = {
            context = 983616;
            output = 384000;
          };
        };
        "deepseek-v4.1-flash" = {
          name = "DeepSeek V4.1 Flash";
          reasoning = true;
          tool_call = true;
          limit = {
            context = 983616;
            output = 384000;
          };
          modalities = {
            input = [
              "text"
              "image"
            ];
            output = [ "text" ];
          };
        };
      };
    };
  };

  # NanoGPT's OpenAI-compatible gateway (https://nano-gpt.com/api/v1). This is
  # the curated selection for the fleet -- fifteen models, deliberately, not
  # the 600-plus-model catalog. opencode needs no declaration at all: models.dev
  # carries the `nano-gpt` provider with the full catalog, keyed from
  # NANO_GPT_API_KEY (see loadKey). pi and dsh ship no such catalog, so this
  # list is the single source their projections below read.
  #
  # The set is the daily driver plus the cheap frontier tier around it (about
  # $0.10-0.15 input and $0.30-0.60 output per million tokens), the stronger
  # MiMo pair, and the GLM 5.3 line (base, flash, and both uncensored
  # variants); every entry must call tools. Muse Ember, Claude Haiku 5.5, GPT
  # 6 Luna, and GLM 5.3 Uncensored bill per token rather than sit in the
  # subscription -- Uncensored is the priciest of the GLM line and is kept for
  # the uncensored tier, not price. Everything else, GLM 5.3 included, ships in
  # the subscription.
  #
  # Gemini 4 Carbon and GPT 6.1 Terra were added on 2026-11-13 as the rungs
  # above that band. Until then the strongest route in this list was DeepSeek
  # V4.1 Flash's 159.4 Epoch Capabilities Index, with nothing to hand a stuck
  # task to. NanoGPT's coding leaderboard (70% LMArena Coding, 30% LMArena
  # WebDev, snapshot 2026-11-13) puts Carbon first at 89.3%, matching LMArena's
  # own coding category (#1 of 416, 1567.2) and Epoch's 169.8 (#2 of 115);
  # Terra is sixth on Epoch at 167.7 for $1/$5. Terra stays alongside Carbon
  # rather than being a cheaper duplicate because Carbon caps combined thinking
  # and output at 32,768 tokens -- tight for one patch across a
  # compositor-sized tree -- while Terra's 128,000 fits it, and both bill per
  # token rather than sit in the subscription.
  #
  # Gemini 4 Neon joined on 2026-11-26 as the deeper-reasoning rung above
  # Carbon: the same 1,048,576-token window, but 65,536 combined thinking and
  # output tokens (Carbon's 32,768 is the tight cap described above) and xhigh
  # on top of Carbon's low/medium/high, described by the gateway for complex
  # coding, document analysis, and scientific problem solving. At $3/$15 per
  # million with $0.15 cache reads it is the priciest route here, so it is the
  # one to reach for when a task needs depth rather than throughput. Its
  # `context` is 983,040 rather than the whole window because the gateway
  # reserves the remaining 65,536 for output and reports that input cap as
  # context_length; models.dev's `nano-gpt` copy agrees, while Carbon keeps
  # 1,048,576 because the gateway lists its window whole. Metadata from the
  # same /api/v1/models?detailed=true read as the rest, re-read 2026-11-26.
  #
  # Metadata is from the provider's own /api/v1/models?detailed=true, checked
  # against models.dev's copy (both live 2026-11-11; Muse Ember shipped that
  # day): `efforts` are the wire values the gateway's reasoning_effort
  # parameter accepts, `cost` is USD per million tokens with NanoGPT's
  # cache-read rate, and `vision` mirrors the capabilities block. Claude Haiku
  # 5.5 and GPT 6 Luna bill more above their long-context thresholds (100k and
  # 200k tokens); `cost` records their base tier. Muse Ember's gateway entry
  # omits the max output, so its output limit follows models.dev's copy, which
  # reports the whole context window. The base and uncensored GLM 5.3 routes
  # were added on 2026-11-12 and passed the same cross-check.
  #
  # Kitani's Evolve Beta joined on 2026-11-25. Calling it is free because
  # Kitani trains on every conversation sent to it and credits the account
  # $0.135/$2.25 per million input/output tokens instead of charging, so `cost`
  # is a real zero rather than an unknown -- and the traffic is training data,
  # which is why the gateway refuses it under zero-data-retention and Private
  # Mode. Treat anything sent to it as public. Text plus up to four images in,
  # tool calling, 200,000-token context and 8,192 out. The gateway advertises
  # no reasoning_effort levels for it, so `efforts` stays empty rather than
  # inventing one the endpoint never listed: it still reasons server-side, the
  # same trade the Go relay's HungerG route makes, and every projection here
  # simply never sends the parameter.
  nanogptModels = [
    {
      id = "google/gemini-4-carbon";
      name = "Gemini 4 Carbon";
      context = 1048576;
      output = 32768;
      vision = true;
      tool_call = true;
      efforts = [
        "low"
        "medium"
        "high"
      ];
      cost = {
        input = 2.0;
        output = 10.0;
        cacheRead = 0.1;
      };
    }
    {
      id = "google/gemini-4-neon";
      name = "Gemini 4 Neon";
      # The gateway reports the input cap, not the 1,048,576-token window; see
      # the note above.
      context = 983040;
      output = 65536;
      vision = true;
      tool_call = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
      ];
      cost = {
        input = 3.0;
        output = 15.0;
        cacheRead = 0.15;
      };
    }
    {
      id = "openai/gpt-6.1-terra";
      name = "GPT 6.1 Terra";
      context = 1050000;
      output = 128000;
      vision = true;
      tool_call = true;
      efforts = [
        "none"
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
      cost = {
        input = 1.0;
        output = 5.0;
        cacheRead = 0.05;
      };
    }
    {
      id = "deepseek/deepseek-v4.1-flash-1017";
      name = "DeepSeek V4.1 Flash 1017";
      context = 1000000;
      output = 384000;
      vision = true;
      tool_call = true;
      efforts = [
        "none"
        "low"
        "high"
        "max"
      ];
      cost = {
        input = 0.1;
        output = 0.6;
        cacheRead = 0.0042;
      };
    }
    {
      id = "xiaomi/mimo-v2.6-flash";
      name = "MiMo V2.6 Flash";
      context = 1048576;
      output = 131072;
      vision = true;
      tool_call = true;
      efforts = [
        "none"
        "high"
      ];
      cost = {
        input = 0.14;
        output = 0.28;
        cacheRead = 0.0028;
      };
    }
    {
      id = "xiaomi/mimo-v2.6-pro";
      name = "MiMo V2.6 Pro";
      context = 1048576;
      output = 131072;
      vision = true;
      tool_call = true;
      efforts = [
        "none"
        "high"
      ];
      cost = {
        input = 0.435;
        output = 0.87;
        cacheRead = 0.0036;
      };
    }
    {
      id = "meta/muse-ember";
      name = "Muse Ember";
      context = 1048576;
      output = 1048576;
      vision = true;
      tool_call = true;
      efforts = [
        "minimal"
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
      cost = {
        input = 0.1;
        output = 0.5;
        cacheRead = 0.004;
      };
    }
    {
      id = "anthropic/claude-haiku-5.5";
      name = "Claude Haiku 5.5";
      context = 1000000;
      output = 128000;
      vision = true;
      tool_call = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
      cost = {
        input = 0.1;
        output = 0.5;
        cacheRead = 0.01;
      };
    }
    {
      id = "openai/gpt-6-luna";
      name = "GPT 6 Luna";
      context = 1050000;
      output = 128000;
      vision = true;
      tool_call = true;
      efforts = [
        "none"
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
      cost = {
        input = 0.1;
        output = 0.5;
        cacheRead = 0.01;
      };
    }
    {
      id = "z-ai/glm-5.3";
      name = "GLM 5.3";
      context = 1048576;
      output = 131072;
      vision = false;
      tool_call = true;
      efforts = [
        "low"
        "high"
        "max"
      ];
      cost = {
        input = 0.6;
        output = 1.1;
        cacheRead = 0.2;
      };
    }
    {
      id = "z-ai/glm-5.3-flash";
      name = "GLM 5.3 Flash";
      context = 1048576;
      output = 131072;
      vision = true;
      tool_call = true;
      efforts = [
        "low"
        "high"
        "max"
      ];
      cost = {
        input = 0.1;
        output = 0.3;
        cacheRead = 0.025;
      };
    }
    {
      id = "z-ai/glm-5.3-uncensored";
      name = "GLM 5.3 Uncensored";
      context = 1048576;
      output = 131072;
      vision = false;
      tool_call = true;
      efforts = [
        "low"
        "high"
        "max"
      ];
      cost = {
        input = 1.25;
        output = 2.25;
        cacheRead = 0.3;
      };
    }
    {
      id = "z-ai/glm-5.3-flash-uncensored";
      name = "GLM 5.3 Flash Uncensored";
      context = 1048576;
      output = 32768;
      vision = true;
      tool_call = true;
      efforts = [
        "low"
        "high"
        "max"
      ];
      cost = {
        input = 0.2;
        output = 0.8;
        cacheRead = 0.07;
      };
    }
    {
      id = "minimax/minimax-m3.1-flash";
      name = "MiniMax M3.1 Flash";
      context = 1048576;
      output = 524288;
      vision = true;
      tool_call = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
      cost = {
        input = 0.15;
        output = 0.6;
        cacheRead = 0.015;
      };
    }
    {
      id = "kitani/evolve-beta";
      name = "Evolve Beta";
      context = 200000;
      output = 8192;
      vision = true;
      tool_call = true;
      # No effort levels on the gateway; see the note above.
      efforts = [ ];
      cost = {
        input = 0.0;
        output = 0.0;
        cacheRead = 0.0;
      };
    }
  ];

  # Qwen Code's model catalog: qwen4-max on the two gateways the fleet already
  # holds keys for, plus Tencent's Hy4 Flash and Kitani's Evolve Beta on
  # NanoGPT. `qwen` speaks OpenAI-compatible chat-completions, so every route
  # sits in its `openai` auth slot; `envKey` names the variable loadKey
  # exports, which keeps the keys out of the settings file the TUI writes. The
  # model registry keys routes by id + baseUrl, so the same model on two
  # gateways is two distinct entries and `/model` picks between them.
  #
  # QwenCloud's Token Plan is the subscription route and the default; its
  # endpoint is the live compatible-mode host (pi-ai's bundled catalog still
  # names the old aliyuncs one -- see the dsh qwen-token-plan-individual route
  # below), and the limits match what pi/dsh declare for qwen4-max. NanoGPT's
  # qwen4-max route bills per token and is the fallback for when the plan is
  # out; its limits are from /api/v1/models?detailed=true (read 2026-11-16):
  # 1M context, 131072 output, text+image input. contextWindowSize drives Qwen
  # Code's compaction budget and modalities.image its image input.
  #
  # Hy4 Flash joined on 2026-11-19, the day it shipped: Tencent's cheap
  # high-volume rung ($0.035/$0.1405 per million tokens, below the curated
  # nanogptModels band), per-token billing, not in the subscription. Same
  # /api/v1/models?detailed=true read: 1M context, 65536 output, text+image
  # input, tool calling, efforts none/high. models.dev does not carry it yet,
  # so the gateway entry is the sole metadata source.
  #
  # Evolve Beta is the same NanoGPT route as the curated nanogptModels entry
  # (free traffic-for-training, text plus four images in, 200,000 context,
  # 8,192 out, no effort levels), repeated here so Qwen Code's `/model` can
  # reach it too. qwenModelEntry carries only the context budget and the image
  # modality, so the zero cost and the training-data caveat stay documented
  # above rather than in the settings file.
  qwenModels = [
    {
      id = "qwen4-max";
      name = "Qwen4 Max (Qwen Cloud)";
      envKey = "QWEN_API_KEY";
      baseUrl = "https://token-plan.maas.qwencloudapi.com/compatible-mode/v1";
      context = 1000000;
      vision = true;
    }
    {
      id = "qwen/qwen4-max";
      name = "Qwen4 Max (NanoGPT)";
      envKey = "NANOGPT_API_KEY";
      baseUrl = "https://nano-gpt.com/api/v1";
      context = 1000000;
      vision = true;
    }
    {
      id = "tencent/hy4-flash";
      name = "Tencent Hy4 Flash (NanoGPT)";
      envKey = "NANOGPT_API_KEY";
      baseUrl = "https://nano-gpt.com/api/v1";
      context = 1048576;
      vision = true;
    }
    {
      id = "kitani/evolve-beta";
      name = "Evolve Beta (NanoGPT)";
      envKey = "NANOGPT_API_KEY";
      baseUrl = "https://nano-gpt.com/api/v1";
      context = 200000;
      vision = true;
    }
  ];

  qwenModelEntry =
    {
      id,
      name,
      envKey,
      baseUrl,
      context,
      vision ? false,
    }:
    {
      inherit
        id
        name
        envKey
        baseUrl
        ;
      generationConfig = {
        contextWindowSize = context;
      }
      // lib.optionalAttrs vision { modalities.image = true; };
    };

  # OpenCode Go, the subscription gateway (`opencode-go` in models.dev and
  # pi-ai's catalogs; OPENCODE_API_KEY from loadKey authenticates, the same
  # secret opencode, pi, dsh, and the desktop client read). The model set is
  # the gateway's own /models list read live on 2026-11-20 -- 31 models, not
  # models.dev's 42: its opencode-go catalog carries eleven entries the
  # gateway no longer serves (space-bunny, cat-jam-free, glm-5.2, ...), which
  # is also why opencode's picker lists more Go models than work.
  #
  # The gateway is multi-protocol and each model names the wire it wants
  # (recommended_api in /models), each with its own base URL:
  #   chat-completions, responses  https://opencode.ai/inference/go/openai/v1
  #   messages                     https://opencode.ai/inference/go/anthropic
  #   generate-content              https://opencode.ai/inference/go/google
  # Both OpenAI wires take the /v1 form as-is (qwen's OpenAI SDKs normalize a
  # trailing /v1 themselves); the anthropic base is versionless because
  # qwen's Anthropic SDK appends /v1/messages (the same convention as dsh's
  # opencode-go-union-alpha route); the google base is versionless because
  # the GenAI SDK appends /v1beta/models/... The dsh routes still name the
  # older zen/go aliases, which also answer, but the gateway's own metadata
  # is what is pinned here.
  #
  # Every entry carries the x-opencode-session header: the gateway 400s
  # MissingSessionID without it (verified against the live endpoint,
  # 2026-11-20). dsh needs no equivalent registration: pi-ai attaches the
  # header natively for its opencode/opencode-go catalog routes (the old
  # `opencode-go-session-header` profile row never matched a shipped plugin
  # and is gone). Qwen Code's schema documents this exact use -- the value is the
  # ${session_id} runtime placeholder, expanded per request from live session
  # state, and outboundCorrelation.allowDynamicHeaderValues in qwenSettings
  # opts into that expansion. Without the switch qwen drops any header value
  # containing a placeholder rather than sending it.
  #
  # gemini-4-argon's recommended wire is `interactions`, an OpenCode-specific
  # API qwen does not speak, but the gateway serves the model on
  # generate-content at the same base, so that wire is declared instead.
  #
  # `efforts` mirror each model's advertised reasoning_effort levels minus
  # none/minimal, for which qwen's effort ladder has no tier: declaring them
  # keeps /effort from sending a level the gateway would reject (undeclared
  # models fall back to the generic low/medium/high/xhigh set, which is wrong
  # for more than half of these). Models with no advertised levels carry an
  # empty list and no declaration, so the server default applies.
  # `vision` mirrors the gateway modalities (image inputs -- deepseek-v4-pro
  # and glm-5.3 really are text-only there, unlike their NanoGPT copies).
  opencodeGoModels = [
    # chat-completions
    {
      id = "deepseek-v4.1-flash";
      name = "DeepSeek V4.1 Flash 1017";
      wire = "chat";
      context = 1000000;
      vision = true;
      efforts = [
        "low"
        "high"
        "max"
      ];
    }
    {
      id = "deepseek-v4-pro";
      name = "DeepSeek V4 Pro";
      wire = "chat";
      context = 1000000;
      vision = false;
      efforts = [
        "high"
        "max"
      ];
    }
    {
      id = "glm-5.3";
      name = "GLM-5.3";
      wire = "chat";
      context = 1000000;
      vision = false;
      efforts = [
        "low"
        "high"
        "max"
      ];
    }
    {
      id = "glm-5.3-flash";
      name = "GLM-5.3-Flash";
      wire = "chat";
      context = 1000000;
      vision = true;
      efforts = [
        "low"
        "high"
        "max"
      ];
    }
    {
      id = "hy3";
      name = "Hy3";
      wire = "chat";
      context = 256000;
      vision = false;
      efforts = [
        "low"
        "high"
      ];
    }
    {
      id = "hy4-preview";
      name = "Hy4 preview";
      wire = "chat";
      context = 1024000;
      vision = false;
      efforts = [ "high" ];
    }
    {
      id = "kimi-k2.7-code";
      name = "Kimi K2.7 Code";
      wire = "chat";
      context = 262144;
      vision = true;
      efforts = [ ];
    }
    {
      id = "kimi-k3";
      name = "Kimi K3";
      wire = "chat";
      context = 1048576;
      vision = true;
      efforts = [ "max" ];
    }
    {
      id = "mimo-v2.6-flash";
      name = "MiMo-V2.6-Flash";
      wire = "chat";
      context = 1048576;
      vision = true;
      efforts = [ ];
    }
    {
      id = "mimo-v2.6-pro";
      name = "MiMo-V2.6-Pro";
      wire = "chat";
      context = 1048576;
      vision = true;
      efforts = [ ];
    }
    {
      id = "minimax-m3.1-flash";
      name = "MiniMax M3.1 Flash";
      wire = "chat";
      context = 1000000;
      vision = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
    }
    {
      id = "longcat-2.0";
      name = "LongCat-2.0";
      wire = "chat";
      context = 1000000;
      vision = false;
      efforts = [ ];
    }
    {
      id = "step-5-preview";
      name = "Step 5 Preview";
      wire = "chat";
      context = 1000000;
      vision = true;
      efforts = [
        "low"
        "medium"
        "high"
      ];
    }
    {
      id = "beam-free";
      name = "Beam Free";
      wire = "chat";
      context = 1048576;
      vision = false;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
    }
    {
      id = "kimi-k3.1-pro";
      name = "Kimi K3.1 Pro";
      wire = "chat";
      context = 1048576;
      vision = true;
      efforts = [
        "low"
        "high"
        "max"
      ];
    }
    {
      id = "iceman-contributor-free";
      name = "Iceman Contributor Free";
      wire = "chat";
      context = 262144;
      vision = false;
      efforts = [ ];
    }
    {
      id = "hy4";
      name = "Hy4";
      wire = "chat";
      context = 1048576;
      vision = true;
      efforts = [ "high" ];
    }
    {
      id = "longcat-2.5-free";
      name = "LongCat 2.5 Free";
      wire = "chat";
      context = 1000000;
      vision = true;
      efforts = [ ];
    }
    {
      id = "hy4-flash-free";
      name = "Hy4 flash Free";
      wire = "chat";
      context = 1048576;
      vision = true;
      efforts = [ "high" ];
    }

    # responses
    {
      id = "grok-4.7";
      name = "Grok 4.7";
      wire = "responses";
      context = 500000;
      vision = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
      ];
    }
    {
      id = "muse-spark-1.2-contributor";
      name = "Muse Spark 1.2 Contributor";
      wire = "responses";
      context = 1048576;
      vision = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
      ];
    }
    {
      id = "muse-spark-1.3-contributor";
      name = "Muse Spark 1.3 Contributor";
      wire = "responses";
      context = 1048576;
      vision = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
      ];
    }
    {
      id = "gpt-5.6-luna";
      name = "GPT-5.6 Luna";
      wire = "responses";
      context = 1050000;
      vision = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
    }
    {
      id = "gpt-6-luna";
      name = "GPT-6 Luna";
      wire = "responses";
      context = 1050000;
      vision = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
    }

    # messages (Anthropic)
    {
      id = "claude-haiku-5-5";
      name = "Claude Haiku 5.5";
      wire = "messages";
      context = 1000000;
      vision = true;
      efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
    }
    {
      id = "minimax-m3";
      name = "MiniMax-M3";
      wire = "messages";
      context = 1000000;
      vision = true;
      efforts = [ ];
    }
    {
      id = "qwen3.8-max";
      name = "Qwen3.8 Max";
      wire = "messages";
      context = 1000000;
      vision = true;
      efforts = [
        "low"
        "medium"
        "xhigh"
      ];
    }
    {
      id = "qwen3.8-flash";
      name = "Qwen3.8 Flash";
      wire = "messages";
      context = 1000000;
      vision = true;
      efforts = [
        "low"
        "medium"
        "xhigh"
      ];
    }
    {
      id = "qwen3.7-plus";
      name = "Qwen3.7 Plus";
      wire = "messages";
      context = 1000000;
      vision = true;
      efforts = [ ];
    }
    {
      id = "qwen4-max";
      name = "Qwen4 Max";
      wire = "messages";
      context = 1000000;
      vision = true;
      efforts = [
        "low"
        "high"
        "xhigh"
      ];
    }

    # generate-content (Google)
    {
      id = "gemini-4-argon";
      name = "Gemini 4 Argon";
      wire = "generate-content";
      context = 1048576;
      vision = true;
      efforts = [
        "low"
        "medium"
        "high"
      ];
    }
  ];

  # The appservice bridge lists models from two sources: this JSON (the full
  # opencode-go catalog) and the provider routes in ~/.dsh/settings.yaml via
  # yq, so !models reflects the same set the web profile can actually use.
  matrixBridgeModels = pkgs.writeText "matrix-bridge-models.json" (
    builtins.toJSON (map (model: { inherit (model) id name; }) opencodeGoModels)
  );

  # Per-wire base URLs; see opencodeGoModels above for the /v1 conventions.
  opencodeGoWires = {
    chat = "https://opencode.ai/inference/go/openai/v1";
    responses = "https://opencode.ai/inference/go/openai/v1";
    messages = "https://opencode.ai/inference/go/anthropic";
    "generate-content" = "https://opencode.ai/inference/go/google";
  };

  opencodeGoEntry =
    model:
    {
      inherit (model) id;
      name = "${model.name} (OpenCode Go)";
      envKey = "OPENCODE_API_KEY";
      baseUrl = opencodeGoWires.${model.wire};
      generationConfig = {
        contextWindowSize = model.context;
        # "\${...}" escapes the interpolation: the JSON carries the literal
        # placeholder for qwen's per-request expansion.
        customHeaders."x-opencode-session" = "\${session_id}";
      }
      // lib.optionalAttrs model.vision { modalities.image = true; };
    }
    // lib.optionalAttrs (model.wire == "responses") { wireApi = "responses"; }
    // lib.optionalAttrs (model.efforts != [ ]) {
      capabilities.reasoning.efforts = model.efforts;
    };

  # Only the catalog, the default selection, the MCP fleet and the Telegram
  # channel are managed: `/model`, `/auth` and the theme picker write the
  # same file, so the merge keeps every other key the TUI has stored. jq's
  # `*` replaces arrays wholesale, so shrinking a protocol's list drops the
  # retired routes from the live document rather than leaving them past the
  # managed list's end; a dropped protocol KEY would linger instead, because
  # the merge is per-key over modelProviders' three protocol objects.
  qwenSettings = {
    # The Qwen Cloud / NanoGPT routes and OpenCode Go's two OpenAI wires
    # share the openai protocol; the gateway's Anthropic and Google wires
    # sit under their own protocol keys so each model is routed by the wire
    # the gateway declares for it. /model switches protocol groups and pins
    # the selection as authType:id plus baseUrl, so the same model id under
    # two protocols (qwen4-max is served by both the Qwen Cloud
    # chat-completions route and the Go messages wire) stays two routes.
    modelProviders = {
      openai =
        (map qwenModelEntry qwenModels)
        ++ (map opencodeGoEntry (
          lib.filter (m: m.wire == "chat" || m.wire == "responses") opencodeGoModels
        ));
      anthropic = map opencodeGoEntry (lib.filter (m: m.wire == "messages") opencodeGoModels);
      gemini = map opencodeGoEntry (lib.filter (m: m.wire == "generate-content") opencodeGoModels);
    };
    security.auth.selectedType = "openai";
    model.name = "qwen4-max";
    model.goalTokenBudget = -1;

    # The ${session_id} placeholder in the OpenCode Go entries' session
    # header expands per request only with this on; qwen drops placeholder
    # header values otherwise (packages/core/src/core/outbound-dynamic-headers.ts
    # in the v0.28.3 tree).
    outboundCorrelation.allowDynamicHeaderValues = true;

    # The four MCP servers opencode and pi register, plus the email bridge,
    # Google Calendar and Viewport computer use that opencode and dsh also
    # mount, in Qwen Code's MCPServerConfig shape: stdio keeps `command` and `args` apart,
    # `timeout` is the tool-call timeout in ms, and streamable HTTP is
    # `httpUrl` (`url` would select SSE). User-scope servers connect without
    # the approval gate that project-level servers (.qwen/settings.json,
    # .mcp.json) get.
    # ripwire resolves from the session PATH (it is in home.packages), and
    # the stdio child inherits the wrapper's environment, so loadKey's exports
    # reach it. xerj and playwright name store paths because a desktop launch
    # may not inherit the interactive PATH.
    mcpServers = {
      ${xerjMcp.name} = {
        command = xerjMcp.launcher;
        timeout = xerjMcp.timeoutMs;
      };

      ripwire = {
        command = "ripwire";
        args = [ "--mcp" ];
      };

      ${pwServerName} = {
        command = builtins.head pwArgv;
        args = builtins.tail pwArgv;
        timeout = pwTimeoutMs;
      };

      # The email bridge dsh mounts (home/email-mcp.nix): the
      # launcher exports the `email-api-key` sops secret as MCP_AUTH_TOKEN,
      # falling back to `wrangler auth token` where it is absent. Like the
      # dsh row, registered on every host -- without the agentic-inbox
      # checkout the server just fails to connect and the session keeps its
      # other tools. The send guardrail rides the Telegram channel
      # instructions below: the bridge's scoped-token mode answers
      # initialize without the Worker's instructions field, so Qwen's
      # server-instruction injection never sees the send rule on the sops
      # path.
      ${emailMcp.name} = {
        command = emailMcp.runner;
        args = [
          emailMcp.bridge
          "--url"
          emailMcp.url
        ];
        timeout = 180000;
      };

      # Google Calendar MCP (home/google-calendar-mcp.nix): the same shared
      # launcher dsh mounts, pointing the server at the
      # `google-calendar-oauth` sops secret with the manual credentials copy
      # as fallback. Hosts without tokens still start -- calendar calls
      # report the missing token file instead of failing the session. Reads
      # and writes go to Sean's own calendar at his request, so no extra
      # policy text like the email server's.
      ${calendarMcp.name} = {
        command = calendarMcp.launcher;
      };
    }
    // lib.optionalAttrs hasViewportMcp {
      # Viewport desktop control (home/viewport-mcp.nix): the stdio server
      # pins the session's own `viewport msg` client and grim, so it can drive
      # the real desktop without depending on the harness shell's PATH. The
      # server and grim store paths are baked into the launcher, so a desktop
      # launch with a minimal environment still reaches the control socket.
      ${viewportMcp.name} = {
        command = builtins.head viewportMcp.argv;
        args = builtins.tail viewportMcp.argv;
        timeout = viewportMcp.timeoutMs;
      };
    };
  }
  # Retained but unused: dsh-im owns the Telegram token and bot now.
  # The Telegram bot, on the same bot token
  # (qwen-bot-telegram-key, which the dsh-im loader exports). Desktop-only:
  # that is where the secret mounts.
  # The adapter long-polls -- it has no webhook mode -- and deletes any
  # webhook left on the bot at startup, so the retired gateway's
  # tg.codebam.ca registration clears itself on the first start. The
  # allowlist is the gateway's old TELEGRAM_ALLOWED_USERS, and groups stay
  # off like the gateway's DM-only policy. Approval mode is left at the
  # attended default: tool approvals surface in the chat as /approve.
  // lib.optionalAttrs isDesktop {
    channels.telegram = {
      type = "telegram";
      token = "$TELEGRAM_BOT_TOKEN";
      privatePolicy = "allowlist";
      allowedUsers = [ "69148517" ];
      sessionScope = "user";
      cwd = "/home/codebam";
      groupPolicy = "disabled";
      # The email send policy rides here because the channel is the fleet's
      # one unattended Qwen surface and this is the managed prompt it reads;
      # interactive sessions still see the confirmation rule in the send
      # tool descriptions. The bridge's scoped-token mode drops the
      # Worker's own instructions (see the email-mcp row above), so this
      # copy is the guardrail that actually reaches the bot.
      instructions =
        "You are Sean's assistant, answering over Telegram. Keep replies short and readable in a chat client: Telegram caps a message at 4096 characters."
        + "\n\n"
        + emailMcp.policy;
    };
  };

  # pi's models.json shape. `nano-gpt` is a new provider rather than an
  # override of a built-in, so it names the endpoint and protocol itself. The
  # compat block is not optional: pi cannot recognise the endpoint, and
  # without it the `developer` role, `store`, and the max_completion_tokens
  # spelling would reach a gateway that follows the classic chat-completions
  # shape. thinkingLevelMap offers exactly the reasoning_effort levels the
  # gateway reports for a model and hides the rest, with off spelled as the
  # gateway's "none".
  nanogptPiModels = map (
    model:
    {
      inherit (model) id name;
      reasoning = model.efforts != [ ];
      input =
        if model.vision then
          [
            "text"
            "image"
          ]
        else
          [ "text" ];
      contextWindow = model.context;
      maxTokens = model.output;
      cost = {
        input = model.cost.input;
        output = model.cost.output;
        cacheRead = model.cost.cacheRead;
        cacheWrite = 0;
      };
    }
    // lib.optionalAttrs (model.efforts != [ ]) {
      thinkingLevelMap = {
        off = if builtins.elem "none" model.efforts then "none" else null;
        minimal = if builtins.elem "minimal" model.efforts then "minimal" else null;
        low = if builtins.elem "low" model.efforts then "low" else null;
        medium = if builtins.elem "medium" model.efforts then "medium" else null;
        high = if builtins.elem "high" model.efforts then "high" else null;
        xhigh = if builtins.elem "xhigh" model.efforts then "xhigh" else null;
        max = if builtins.elem "max" model.efforts then "max" else null;
      };
    }
  ) nanogptModels;

  # dsh's llm-pi-ai route takes the same catalog as YAML. Every emitted line
  # carries its final indentation: the route sits at the same depth as dsh's
  # other hand-declared routes, and the heredoc dedent only strips the
  # literal indent before the interpolation. dsh's reasoningEfforts key means
  # "selectable": only the levels the gateway reports are emitted, and an
  # unsupported level stays hidden (an explicit empty `off:` would declare it
  # selectable and send nothing).
  nanogptDshModelYaml =
    model:
    lib.concatStringsSep "\n" (
      [
        "        - id: ${model.id}"
        "          name: ${model.name}"
        "          contextWindow: ${toString model.context}"
        "          maxTokens: ${toString model.output}"
        "          input:"
        "            - text"
      ]
      ++ lib.optional model.vision "            - image"
      ++ (
        if model.efforts == [ ] then
          [ "          reasoningEfforts: false" ]
        else
          [ "          reasoningEfforts:" ]
          ++ lib.optional (builtins.elem "none" model.efforts) "            off: none"
          ++ lib.optional (builtins.elem "minimal" model.efforts) "            minimal: minimal"
          ++ lib.optional (builtins.elem "low" model.efforts) "            low: low"
          ++ lib.optional (builtins.elem "medium" model.efforts) "            medium: medium"
          ++ lib.optional (builtins.elem "high" model.efforts) "            high: high"
          ++ lib.optional (builtins.elem "xhigh" model.efforts) "            xhigh: xhigh"
          ++ lib.optional (builtins.elem "max" model.efforts) "            max: max"
      )
    );

  nanogptDshModelsYaml = lib.concatStringsSep "\n" (
    [ "      models:" ] ++ map nanogptDshModelYaml nanogptModels
  );

  # Headroom opencode keeps before it auto-compacts; see `compaction` below.
  compactionReserved = 20000;

  # The desktop client of the v2 line: upstream's 2.0.x AppImage, and
  # the build that hosts the integrated browser the agent's browser.* tools
  # attach to. The historical `-beta` name stays so the command, desktop-entry
  # id, and icon names don't change. Wrapped with loadKey because a .desktop
  # launch inherits no shell environment, and it needs the same provider secrets
  # as the CLI.
  opencode-desktop-beta = pkgs.symlinkJoin {
    name = "opencode-desktop-beta-wrapped-${pkgs.opencode-desktop-beta.version}";
    paths = [ pkgs.opencode-desktop-beta ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/opencode-desktop-beta --run '. ${loadKey}'
    '';
  };

  # The v2 line of the agent (npm @opencode/cli, installed as `opencode` from
  # the registry binaries in pkgs/opencode-cli.nix). Wrapped with loadKey so it
  # sees the same provider secrets as the other agents.
  #
  # OPENCODE_DISABLE_AUTOUPDATE: the CLI polls
  # opencode.ai/update/api/<platform>/<arch>/npm on a 10-minute interval and,
  # when it recognises its own install method (npm/pnpm/bun/yarn -g), offers to
  # reinstall itself. A /nix/store binary is read-only and pkged here, so both
  # the poll and the offer are noise. ripgrep joins PATH because opencode
  # shells out to `rg` for grep/search and the wrapper is the only place to
  # name it.
  #
  # OPENCODE_DISABLE_FILEWATCHER: opencode 2.0.12's background service leaks
  # inotify watches until the user-wide pool is exhausted; after that even
  # unrelated apps fail to watch files and the next TUI start dies with ENOSPC
  # (anomalyco/opencode#48384). The service inherits this environment and
  # server-process maps it to `fs.filewatcher: false`, which makes the watcher
  # service a no-op. This trades config/skill hot reload (restart the session
  # to reload) for not wedging the watch pool; drop it when upstream fixes the
  # leak. `opencode service restart` releases watches an older server holds.
  opencode = pkgs.symlinkJoin {
    name = "opencode-wrapped-${pkgs.opencode-cli.version}";
    paths = [ pkgs.opencode-cli ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/opencode \
        --run '. ${loadKey}' \
        --prefix PATH : ${lib.makeBinPath [ pkgs.ripgrep ]} \
        --set OPENCODE_DISABLE_AUTOUPDATE true \
        --set OPENCODE_DISABLE_FILEWATCHER true
    '';
  };

  # qwen and qwen-code-desktop are gone; pi is back. Its wrapper sits below,
  # rebuilt from pkgs/pi-coding-agent.nix (the v1.8.0 release rather than the
  # nixpkgs pin's 1.7.0). Everything declared around the harnesses stays --
  # the catalogs, the ~/.qwen/settings.json and ~/.pi settings merges, the MCP
  # rows, the secrets -- so dropping or re-adding one is a wrapper here plus a
  # home.packages line below.

  # Pi ships its own updater and an install/version ping, neither of which
  # applies to a /nix/store copy it cannot write to. loadKey exports the same
  # provider secrets the other harnesses get, which is how the qwen, NanoGPT
  # and OpenCode Go routes in ~/.pi/agent/models.json authenticate.
  pi = pkgs.symlinkJoin {
    name = "pi-coding-agent-wrapped-${pkgs.pi-coding-agent.version}";
    paths = [ pkgs.pi-coding-agent ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/pi \
        --run '. ${loadKey}' \
        --set PI_SKIP_VERSION_CHECK 1 \
        --set PI_TELEMETRY 0
    '';
  };

  # The dashboard run with the same provider environment a terminal pi has.
  # It is not cosmetic: the registry lists a model only when its provider has
  # a credential -- a resolvable `apiKey` in the block, or a stored entry in
  # ~/.pi/agent/auth.json -- and never falls back to ambient env keys on its
  # own. Without loadKey here, every env-keyed route in ~/.pi/agent/models.json
  # (nano-gpt, llama-cpp, exl3) resolves to an empty key and the dashboard
  # lists only the providers whose key is a literal. Sessions it spawns
  # inherit the same environment, which the pi wrapper would have supplied
  # anyway.
  piDashboard = pkgs.symlinkJoin {
    name = "pi-agent-dashboard-wrapped-${pkgs.pi-agent-dashboard.version}";
    paths = [ pkgs.pi-agent-dashboard ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/pi-dashboard --run '. ${loadKey}'
    '';
  };

  # DeepSeek Harness (`dsh`), packaged in pkgs/dsh.nix. Wrapped with loadDshKey
  # for the same reason as opencode and pi: its llm-pi-ai `opencode-go` routes
  # name the OPENCODE_API_KEY credential reference, and the credential store
  # falls back to the launch environment, so exporting the keys here is what
  # makes the routes authenticate without a secret in settings.yaml. loadDshKey
  # also exports both Go subscriptions, with OPENCODE_API_KEY following the
  # `dsh-subscription` choice, so a route bills whichever subscription the
  # choice names. dsh's
  # own wrapper already adds --expose-internals for its HMR plugin; wrapProgram
  # preserves that and only prepends the environment load.
  dsh = pkgs.symlinkJoin {
    name = "dsh-wrapped-${pkgs.dsh.version}";
    paths = [ pkgs.dsh ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/dsh --run '. ${loadDshKey}'
    '';
  };

  # The web profile's persistent front door. dsh refuses --host 0.0.0.0, so
  # the server itself stays on loopback; Tailscale Serve on :443 (directly on
  # nixos-server, via nginx on nixos-desktop) owns the tailnet-facing TLS
  # endpoint under /dsh/.
  dshWebBackendPort = 3080;

  # PI Dashboard's loopback port (pkgs/pi-agent-dashboard.nix). Its own
  # default is 8000; nothing else on the desktop claims it.
  piDashboardPort = 8000;

  # The tailnet origin the dashboard is served on (Tailscale Serve :8444,
  # desktop/configuration/systemd.nix). It refuses a Host it has not been told
  # about -- 403 "This address is not allowed" -- and the Serve proxy forwards
  # this MagicDNS name, so the name and its URL are merged into the
  # dashboard's own config at activation. Same static name as the nginx vhost.
  piDashboardHost = "nixos-desktop.tail7d7a2.ts.net";
  piDashboardBaseUrl = "https://${piDashboardHost}:8444";

  # The dashboard owns ~/.pi/dashboard/config.json: it writes tokens, the
  # resolved Node runtime and every settings-UI change into it, so a
  # home-manager symlink would make the file read-only and break the app.
  # Merge the admission keys instead, leaving everything else alone.
  piDashboardConfigMerge = pkgs.writeShellScript "pi-dashboard-config-merge" ''
    cfg="$HOME/.pi/dashboard/config.json"
    mkdir -p "$(dirname "$cfg")"
    if [ ! -f "$cfg" ]; then
      printf '{\n  "allowedHosts": ["%s"],\n  "publicBaseUrls": ["%s"]\n}\n' \
        "${piDashboardHost}" "${piDashboardBaseUrl}" > "$cfg"
      exit 0
    fi
    tmp=$(mktemp)
    ${pkgs.jq}/bin/jq --arg host "${piDashboardHost}" --arg url "${piDashboardBaseUrl}" '
      .allowedHosts = (((.allowedHosts // []) + [$host]) | unique)
      | .publicBaseUrls = (((.publicBaseUrls // []) + [$url]) | unique)
    ' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
  '';

  # dsh-web runs persistently on both desktop and nixos-server (autostarted on
  # boot via default.target + user linger), exposed at
  # https://<host>.<tailnet>.ts.net/dsh/.
  isDesktop = osConfig.networking.hostName == "nixos-desktop";
  isServer = osConfig.networking.hostName == "nixos-server";
  hasDshWeb = isDesktop || isServer;

  # The llama-server router (desktop/configuration/services.nix) runs on the
  # desktop only. Agents on the desktop reach it on loopback; every other host
  # reaches the same router over the tailnet at the desktop's stable Tailscale
  # address. nixos-server pins that name in /etc/hosts
  # (server/configuration/networking.nix) so resolution never depends on
  # tailscaled's DNS state; the laptop and Deck resolve it via MagicDNS.
  llamaBaseUrl =
    if isDesktop then "http://127.0.0.1:8080/v1" else "http://nixos-desktop.tail7d7a2.ts.net:8080/v1";

  # Headless server hosts (no compositor/graphical session) keep the CLI
  # harnesses and headless browser/MCP tools, while dropping desktop GUIs
  # (opencode-desktop-beta) and Viewport compositor control (viewport MCP,
  # dsh-tool-viewport).
  isHeadless = !(osConfig.programs.sway.enable or false);
  hasViewportMcp = !isHeadless;

  # Rootless podman exists on desktop and laptop; headless server hosts also
  # carry the interactive dsh profile files and `dsh-tool-nu`, while the Steam
  # Deck keeps dsh's default state.
  podmanEnabled = osConfig.virtualisation.podman.enable or false;
  hasInteractiveDsh = podmanEnabled || isHeadless;
  hasDshViewport = podmanEnabled && !isHeadless;

  # The interactive dsh profiles share the hand-written OpenCode Go route
  # rows (`opencode-go-deepseek`, `opencode-go-union-alpha`,
  # `opencode-go-hungerg`). The x-opencode-session header OpenCode Go asks
  # for needs no registration: pi-ai attaches it to the `opencode-go`
  # catalog route from its own catalog provider, and the gateway answers
  # the hand-written rows' requests without it (live-confirmed 2026-12-05).
  #
  # YAML fragment listing every model a delegated child may be pointed at: the
  # whole OpenCode Go catalog and the curated NanoGPT catalog. A route missing
  # from `allowedModels` is simply not offered in the subagent model picker, so
  # both families are enumerated from the same lists the routes themselves
  # declare -- a NanoGPT id that is not one of the fifteen would have no route
  # to run on anyway.
  subagentModelsYaml = lib.concatStringsSep "\n" (
    map (m: "          - provider: opencode-go\n            model: ${m.id}") opencodeGoModels
    ++ map (m: "          - provider: nano-gpt\n            model: ${m.id}") nanogptModels
  );

  # dsh-web-app's bundle inserts `subagent-model-selection-settings`, and an
  # id-targeted patch row with no `insert` overrides that EXISTING row's
  # config. The scoped `dsh-tui-subagent-model-selection-settings` id the
  # old dsh-tui bundle carried is gone with that bundle (current dsh ships no
  # TUI app), so the second row it needed was dropped.
  subagentModelSelectionConfigYaml =
    "        enabled: true\n        allowedModels:\n" + subagentModelsYaml;

  dshProfilePatchCore = ''

    # Your patch layer for this dsh profile, applied after every bundle layer:
    # a top-level YAML array of loader patch entries (id-targeted config
    # overrides, disables, and insert lists; `!!js` expressions allowed).
    #
    # Managed by home-manager (home/agents.nix); make changes in the flake,
    # not under ~/.dsh.

    # Full-access defaults + subagent delegation limits. These are host-level
    # (volatile) settings; the values below are the deployment base that new
    # sessions inherit, and the Settings UI can still override them.
    - id: permission
      config:
        defaultPreset: danger-full-access

    - id: subagent
      config:
        maxDepth: 2
        maxActiveSubagents: 100

    - id: subagent-model-selection-settings
      config:
    ${subagentModelSelectionConfigYaml}

    # The Minimal-Agents agent preset: the shipped `minimal` composition plus
    # workspace instructions, the subagent delegation tools, and local skills.
    # Declared as a `@deepseek-ai/dsh-agent-preset` row: dsh 0.2.x replaced the
    # `$DSH_HOME/.agent-presets` directory form with declaration rows carried by
    # patch layers, so this profile patch is where the preset is registered now.
    #
    # The persona block is `minimal`'s verbatim (fixed prompt, complete: true, no
    # runtime context), so identity/Web/tool-guidance sections still cannot add
    # prompt text here, and the persistent shell is still the only built-in shell.
    # `suffix` states the working directory for the same reason pkgs/dsh.nix adds it
    # to the shipped `minimal`: complete: true suppresses the runtime-context snapshot.
    #
    # The delegation rows mirror the dsh-base bundle's four, minus `tool-workflow`
    # and `tool-ralph`: "agents" means spawning and steering subagents, not the
    # workflow engine. A spawned child inherits this preset by joining the parent's
    # standing composition (AgentPresets.composeFrom), so a delegated agent gets the
    # same shell and this same toolset; `maxDepth` is left at its package default.
    #
    # The `subagents` registry and its spawn/fork backends live in the HOST
    # composition, which mounts them directly). These rows therefore register the
    # delegation TOOLS only and must NOT be isolated: their `subagents` inject has
    # to resolve that host registry. That is why this group has no `isolate` block,
    # unlike `persistent-shell` below, whose PTY registry is agent-owned.
    - insert:
        - id: preset-minimal-agents
          name: '@deepseek-ai/dsh-agent-preset'
          config:
            id: minimal-agents
            name: Minimal-Agents
            description: Minimal's fixed persona and persistent shell, plus workspace instructions (AGENTS.md/CLAUDE.md), local skills (filesystem provider + skill catalog/loader) and the subagent delegation tools (subagent, subagent_fork, send_message, interrupt_agent, list_agents).
            order: 6
            plugins:
              - id: persona
                name: '@deepseek-ai/dsh-persona'
                config:
                  prefix: You are a helpful software engineer assistant.
                  suffix: Your working directory is {{cwd}}.
                  complete: true
                  includeRuntimeContext: false

              # dsh-web disables dsh-base's host-level agent-instructions row and makes
              # each preset opt in (standard does). minimal does not, so without this row
              # a minimal-agents session never receives `$DSH_HOME/AGENTS.md` or the repo
              # `AGENTS.md` chain -- not as a system prompt and not as a system-reminder.
              # The persona's `complete: true` only suppresses system-prompt sections; this
              # plugin injects workspace context as a separate user-message baseline.
              - id: agent-instructions
                name: '@deepseek-ai/dsh-agent-instructions'
                config:
                  maxBytes: 65536

              # The PTY registry is an agent-owned service, so it lives in an entry-local
              # realm. The backend still consumes the host sandbox policy and subprocess
              # implementation, while the tool registers into this agent's scoped catalog.
              # Exactly one shell stack mounts per host: the bash stack gates off win32 and
              # its pwsh twin gates off POSIX, mirroring the one-shot shell rows.
              - id: persistent-shell
                name: cordis:group
                group: true
                isolate:
                  terminals: true
                config:
                  - id: pty
                    name: '@deepseek-ai/dsh-terminal'

                  - id: terminal-bash
                    name: '@deepseek-ai/dsh-terminal-bash'
                    disabled: !!js process.platform === 'win32'
                    config:
                      timeoutMs: 300000

                  - id: persistent-bash
                    name: '@deepseek-ai/dsh-tool-bash-persistent'
                    disabled: !!js process.platform === 'win32'
                    config:
                      timeoutMs: 300000
                      description: |-
                        Run commands in a bash shell
                        * When invoking this tool, the contents of the "command" parameter does NOT need to be XML-escaped.
                        * Network access depends on the task environment. Prefer configured mirrors/proxies when they are available.
                        * State is persistent across command calls and discussions with the user.
                        * To inspect a particular line range of a file, e.g. lines 10-25, try 'sed -n 10,25p /path/to/the/file'.
                        * Please avoid commands that may produce a very large amount of output.
                        * Please run long lived commands in the background, e.g. 'sleep 10 &' or start a server in the background.

                  - id: terminal-pwsh
                    name: '@deepseek-ai/dsh-terminal-bash'
                    disabled: !!js process.platform !== 'win32'
                    config:
                      shellDialect: pwsh
                      timeoutMs: 300000

                  - id: persistent-pwsh
                    name: '@deepseek-ai/dsh-tool-pwsh-persistent'
                    disabled: !!js process.platform !== 'win32'
                    config:
                      timeoutMs: 300000
                      description: |-
                        Run commands in a PowerShell shell
                        * When invoking this tool, the contents of the "command" parameter does NOT need to be XML-escaped.
                        * You don't have access to the internet via this tool.
                        * State is persistent across command calls and discussions with the user.
                        * Use native Windows paths (C:\...) and $env:NAME variables; this is PowerShell, not bash.
                        * Please avoid commands that may produce a very large amount of output.
                        * Please run long lived commands in the background, e.g. 'Start-Job' or start a server with Start-Process.

              # Compaction: `/compact` and automatic history compaction are
              # agent-plane choices, so a preset that omits this group has neither.
              # The isolate realm keeps this preset's compaction instance private,
              # like persistent-shell above.
              - id: compaction
                name: cordis:group
                group: true
                isolate:
                  compaction: true
                  toolResultPruner: true
                config:
                  - id: compaction-basic
                    name: '@deepseek-ai/dsh-compaction-basic'
                    config:
                      # Default headroomTokens (65536) clamps ~180K-200K models
                      # down to ~55-60% via floor(min(W * ratio, W - O - headroom)).
                      # 8192 headroom + 0.88 ratio compacts at ~86-88% instead,
                      # while explicit maxTokens keeps summary output generous.
                      thresholdRatio: 0.88
                      headroomTokens: 8192
                      maxTokens: 16384

                  - id: command-compact
                    name: '@deepseek-ai/dsh-command-compact'

                  - id: tool-result-pruner
                    name: '@deepseek-ai/dsh-compaction-tool-result-pruner'
                    config:
                      thresholdChars: 8192
                      headChars: 4096
                      tailChars: 1024

              # Continuous delegation: the spawn/fork tools plus the control API over
              # continuable children (`send_message`/`interrupt_agent` and `list_agents`).
              - id: delegation
                name: cordis:group
                group: true
                config:
                  - id: tool-subagent-control
                    name: '@deepseek-ai/dsh-tool-subagent-control'

                  - id: tool-subagent-list-agents
                    name: '@deepseek-ai/dsh-tool-subagent-control/list-agents'

                  - id: tool-subagent
                    name: '@deepseek-ai/dsh-tool-subagent'
                    config:
                      provider: spawn
                      toolName: subagent
                      backgroundMode: continuable

                  - id: tool-subagent-fork
                    name: '@deepseek-ai/dsh-tool-subagent'
                    config:
                      provider: fork
                      toolName: subagent_fork
                      backgroundMode: one-shot

              # Skills: the Web surface disables the host-level `skill-filesystem` and
              # `tool-skill` rows and leaves local discovery to each agent preset (see
              # @deepseek-ai/dsh-web-app's patch), so `minimal` alone composes an empty
              # catalog -- no `/` suggestions in the composer and no model-facing
              # `skill` tool. These two rows restore the shipped `standard` preset's
              # arrangement: the filesystem provider contributes `~/.dsh/skills` and
              # the project roots to this agent's registry scope, and `tool-skill`
              # renders the catalog and loader (and owns the `/name` gesture boundary).
              # The skill registry itself stays host-level and shared; these rows only
              # add this preset's provider and consumer.
              - id: skill-filesystem
                name: '@deepseek-ai/dsh-skill-filesystem'

              - id: tool-skill
                name: '@deepseek-ai/dsh-tool-skill'
  ''
  + lib.optionalString hasInteractiveDsh ''
    # @codebam/dsh-tool-nu: the model-facing `nu` tool, beside `bash`. It
    # consumes the mounted ctx.shell provider, so do NOT disable or replace
    # bash-sandbox / tool-bash; the stock bash tool and world are unchanged.
    - insert:
        - id: tool-nu
          name: ${config.home.homeDirectory}/.dsh/profiles/tool-nu/index.mjs
          disabled: !!js process.platform === 'win32'
          config:
            executable: ${pkgs.nushell}/bin/nu
            enableRunInBackground: true
  ''
  + lib.optionalString hasDshViewport ''
    # @codebam/dsh-tool-viewport: see and drive the Viewport desktop —
    # screenshot, pointer, click, scroll, type, keys — through the trusted
    # `viewport msg` client. Captures go through grim.
    #
    # `executable` must name the SAME build the session runs: the control
    # socket only accepts synthetic input from the session's own
    # executable, so after a rebuild that changes viewport, restart the
    # session before the tool can reach it (a mismatch is refused as an
    # untrusted client). /run/current-system/sw/bin/viewport is that binary
    # while the session is current. Socket and Wayland display are left to
    # the harness environment (VIEWPORT_SOCKET / XDG_RUNTIME_DIR /
    # WAYLAND_DISPLAY), so no pins here; the pinned form in the plugin's
    # examples/mount.yml is for throwaway headless instances only.
    - insert:
        - id: tool-viewport
          name: ${config.home.homeDirectory}/.dsh/profiles/viewport-tool/index.mjs
          disabled: !!js process.platform === 'win32'
          config:
            executable: /run/current-system/sw/bin/viewport
  '';

  # dsh 0.2.x keeps plugin config in the active profile's patch: the legacy
  # harness-home settings.yaml is imported once into whichever profile boots
  # first, and that import cannot persist into a read-only store symlink
  # (patch targets must be writable). The interactive profiles therefore get
  # the llm-pi-ai provider set in the patch itself, rendered from the same
  # dshSettings document so the two cannot drift; profiles with writable
  # patches keep receiving it through settings.yaml's one-shot import.
  dshProfilePatch = pkgs.runCommand "dsh-profile-patch.yml" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
    cat ${pkgs.writeText "dsh-profile-patch-core.yml" dshProfilePatchCore} > $out
    {
      printf '%s\n' \
        '- id: llm-pi-ai' \
        "  name: '@deepseek-ai/dsh-llm-pi-ai'" \
        '  config:'
      ${pkgs.yq-go}/bin/yq '.llm-pi-ai' ${dshSettings} | ${pkgs.gnused}/bin/sed 's/^/    /'
    } >> $out
  '';

  # Desktop-only dsh command: source the model API keys outside the harness
  # (loadDshKey -- both OpenCode Go subscriptions resolve; a one-off
  # `DSH_OPENCODE_SUB=2 dsh` runs this session against the second), then run
  # the upstream binary. Starting in $HOME is refused: dsh's built-in sandbox
  # roots its writable workspace at the process cwd, so $HOME would hand the
  # agent the whole home directory.
  dshSandboxed = pkgs.writeShellApplication {
    name = "dsh";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gh
    ];
    text = ''
      set -eu
      # shellcheck source=/dev/null
      . ${loadDshKey}
      case "$PWD" in
        "$HOME")
          echo "dsh: refusing to start in \$HOME; cd into a project directory first" >&2
          exit 2
          ;;
        "$HOME"/* | /persistent/* | /tmp | /tmp/*) ;;
        *)
          echo "dsh: refusing unsupported workspace $PWD; start under \$HOME, /persistent, or /tmp" >&2
          exit 2
          ;;
      esac
      exec ${lib.getExe pkgs.dsh} "$@"
    '';
  };

  dshInstalled = if isDesktop then dshSandboxed else dsh;

  # Tailscale Serve forwards the browser's original Host header, so dsh's
  # browser-trust fence has to trust the MagicDNS authority. Resolve it at
  # start instead of embedding <host>.<tailnet>.ts.net in this repo; Serve
  # terminates TLS on 443 and strips /dsh/, so the bare MagicDNS hostname is
  # the exact authority the browser sends.
  dshWebServe = pkgs.writeShellApplication {
    name = "dsh-web-serve";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gh
      pkgs.jq
      pkgs.tailscale
    ];
    text = ''
      set -eu
      # shellcheck source=/dev/null
      . ${loadDshKey}
      # dsh-im's channel credential refs (Telegram, Matrix) come from sops.
      # shellcheck source=/dev/null
      . ${loadDshImKeys}
      authority=$(tailscale status --json | jq -r '.Self.DNSName | rtrimstr(".")')
      exec ${lib.getExe pkgs.dsh} web \
        --host 127.0.0.1 \
        --port ${toString dshWebBackendPort} \
        --no-open \
        --public-url "https://$authority/dsh/" \
        --trusted-host "$authority"
    '';
  };

  # Flip which OpenCode Go subscription the dsh launchers resolve
  # OPENCODE_API_KEY to. Writes the choice file read by loadDshKey and
  # restarts the web UI so it picks the change up; running terminal sessions
  # keep their old key, so start a new one (or run `DSH_OPENCODE_SUB=2 dsh`
  # for a one-off). Only dsh consults this; the other agents keep their own
  # key wiring.
  dshSubscription = pkgs.writeShellApplication {
    name = "dsh-subscription";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      set -eu
      choice_file="$HOME/.dsh/opencode-subscription"
      case "''${1:-show}" in
        show)
          if [ -r "$choice_file" ]; then cat "$choice_file"; else echo 1; fi
          ;;
        1 | 2)
          mkdir -p "$(dirname "$choice_file")"
          echo "$1" > "$choice_file"
          echo "dsh: OpenCode Go subscription $1 is now the choice"
          if systemctl --user cat dsh-web.service >/dev/null 2>&1; then
            systemctl --user restart dsh-web.service
            echo "dsh-web restarted with the new choice"
          fi
          echo "start new terminal sessions to pick it up (or DSH_OPENCODE_SUB=$1 dsh for one-off)"
          ;;
        *)
          echo "usage: dsh-subscription [1|2]" >&2
          exit 2
          ;;
      esac
    '';
  };

  # dsh only prints its loopback URL; the browser's first visit has to carry
  # the per-process launch token to the Serve authority. The signed session
  # cookie it mints persists across dsh restarts (the signing secret lives in
  # ~/.dsh/.credentials.yaml), so this is a recovery path, not a daily command.
  #
  # The URL line is emitted by the dsh process itself; select the current
  # systemd invocation instead of filtering on MainPID so the token still
  # resolves across restarts and wrapper changes.
  dshWebUrl = pkgs.writeShellApplication {
    name = "dsh-web-url";
    runtimeInputs = [
      pkgs.jq
      pkgs.systemd
      pkgs.tailscale
    ];
    text = ''
      authority=$(tailscale status --json | jq -r '.Self.DNSName | rtrimstr(".")')
      main_pid=$(systemctl --user show -p MainPID --value dsh-web.service)
      if [ -z "$main_pid" ] || [ "$main_pid" = "0" ]; then
        echo "dsh-web.service is not running" >&2
        exit 1
      fi
      invocation_id=$(systemctl --user show -p InvocationID --value dsh-web.service)
      if [ -z "$invocation_id" ]; then
        echo "dsh-web.service has not announced its URL yet" >&2
        exit 1
      fi

      token=""
      while IFS= read -r line; do
        case "$line" in
          "dsh web: "*"?token="*)
            token=''${line#*token=}
            break
            ;;
        esac
      done < <(journalctl --user -u dsh-web.service "_SYSTEMD_INVOCATION_ID=$invocation_id" -b --no-pager -o cat)

      if [ -z "$token" ]; then
        echo "dsh-web.service has not announced its URL yet" >&2
        exit 1
      fi

      printf 'https://%s/dsh/?token=%s\n' "$authority" "$token"
    '';
  };

  piSettings = {
    # The local llama-server router (llama-cpp below), not a hosted plan: the
    # desktop runs the Qwen4 35B-A3B preset for daily work, so the default
    # starts there instead of on a metered provider.
    defaultProvider = "llama-cpp";
    defaultModel = "qwen4-35b-a3b-rocmfp3";
    enableInstallTelemetry = false;
    # Adjust per session with the thinking-level picker when a task wants
    # more or less.
    defaultThinkingLevel = "medium";
    # qwen4's thinking map is complete (unlike qwen3.8-flash's high/max-only
    # one), but pin the level so a preset swap cannot leave startup clamping
    # an unsupported value.
    modelThinkingLevels."llama-cpp/qwen4-35b-a3b-rocmfp3" = "high";
    modelThinkingLevels."llama-cpp/qwen4-35b-a3b-rocmfp4-fast" = "high";
    modelThinkingLevels."llama-cpp/qwen4-35b-a3b" = "high";
    # Pi has no permission system, so this is the one guardrail it offers:
    # never load a project's own settings, resources, or extensions without an
    # explicit `/trust`.
    defaultProjectTrust = "never";
  };

  # pi 0.84.2 bundled an OpenRouter catalog that predates the Pareto router
  # (it knows openrouter/auto, auto-beta, free, and fusion), so the model is
  # added by hand. Custom models are upserted by id into the built-in
  # provider, which keeps its baseUrl and auth.
  #
  # samplingParams is merged verbatim into the request body, which is how the
  # router plugin gets through. Metadata mirrors openrouter/auto: the router
  # advertises a 2M window and variable pricing, so cost is left at zero
  # rather than guessed at.
  #
  # The Qwen side needs no provider of its own: pi ships
  # `qwen-token-plan-individual`, the narrow Personal-Edition catalog on the
  # same compatible-mode endpoint, keyed from QWEN_TOKEN_PLAN_API_KEY (which
  # the wrapper above exports from the same secret as QWEN_API_KEY). The
  # custom entries below upsert by id because pi ships a fixed list:
  #   - qwen3.8-flash is served by the subscription but missing from the
  #     individual catalog, so it is added with the metadata pi's broader
  #     qwen-token-plan catalog carries for it.
  #   - deepseek-v4.1-flash (QwenCloud release 2026-09-13) postdates the
  #     bundled catalog, so it is declared here rather than waiting for a
  #     pi-ai bump.
  #   - deepseek-v4-pro-0813 is in the catalog but not the subscription;
  #     models.json cannot remove built-in models, so it stays listed and
  #     simply errors if selected.
  piModels = {
    # Local Ollama. apiKey is the documented placeholder — Ollama ignores it,
    # but pi keeps the model listed (auth-required) until a dummy value is set.
    # _launch is not a pi models.json field (docs/models.md); kept as-is in case
    # another host consumes this entry.
    providers = {
      ollama = {
        api = "openai-completions";
        apiKey = "ollama";
        baseUrl = "http://127.0.0.1:11434/v1";
        models = [
          {
            _launch = true;
            contextWindow = 153600; # ~150k; qwen3.8:160k's max context is 160k, leave headroom
            id = "qwen3.8:160k";
            input = [
              "text"
              "image"
            ];
            reasoning = true;
          }
          {
            _launch = true;
            contextWindow = 153600; # same 160k tag, same headroom
            id = "orcarouter/Qwen3.8-27B-Uncensored:160k";
            input = [
              "text"
              "image"
            ];
            name = "Qwen3.8 27B Uncensored (160k)";
            reasoning = true;
          }
          {
            _launch = true;
            contextWindow = 251904; # 262k tag less 10k, same headroom rule as :160k
            id = "qwen3.8-cyber-iq4xs:262k";
            input = [
              "text"
              "image"
            ];
            name = "Qwen3.8 27B Cyber IQ4_XS (262k)";
            reasoning = true;
            # This tag's chat template takes low/medium/xhigh only (xhigh is
            # its default) and 500s on off/minimal/high, unlike the base
            # qwen3.8 tags' off/high/max, so clamp pi's top levels onto xhigh.
            thinkingLevelMap = {
              off = null;
              minimal = null;
              low = "low";
              medium = "medium";
              high = "xhigh";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
        ];
      };
      # llama-server router (desktop/configuration/services.nix); the endpoint
      # comes from llamaBaseUrl (loopback on the desktop, tailnet elsewhere).
      # Qwen4 accepts reasoning_effort in {off, low, high, xhigh}.
      llama-cpp = {
        api = "openai-completions";
        apiKey = "$LLAMA_API_KEY";
        baseUrl = llamaBaseUrl;
        models = [
          {
            _launch = true;
            contextWindow = 245760; # 256k ctx less 16k output headroom
            id = "qwen4-35b-a3b-rocmfp3";
            input = [
              "text"
              "image"
            ];
            maxTokens = 131072;
            name = "Qwen4 35B-A3B (ROCmFP3, 4.26bpw, 256k)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
          {
            _launch = true;
            contextWindow = 114688; # 128k ctx less 16k output headroom
            id = "qwen4-35b-a3b-rocmfp4-fast";
            input = [
              "text"
              "image"
            ];
            maxTokens = 65536;
            name = "Qwen4 35B-A3B (ROCmFP4-FAST, 4.68bpw, 128k)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
          {
            _launch = true;
            contextWindow = 245760; # 256k ctx less 16k output headroom
            id = "qwen4-35b-a3b";
            input = [
              "text"
              "image"
            ];
            maxTokens = 131072;
            name = "Qwen4 35B-A3B (UD-Q3_K_XL, 256k)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
          {
            _launch = true;
            contextWindow = 114688; # 128k ctx less 16k output headroom
            id = "qwen4-35b-a3b-abliterated";
            input = [
              "text"
              "image"
            ];
            maxTokens = 65536;
            name = "Qwen4 35B-A3B Abliterated (ROCmFP4-STRIX_LEAN, 128k)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
          {
            _launch = true;
            contextWindow = 376832; # 384k per-slot ctx (768k / 2 slots) less 16k output headroom
            id = "qwen4-35b-a3b-uncensored-iq2xxs";
            input = [
              "text"
              "image"
            ];
            maxTokens = 131072;
            name = "Qwen4 35B-A3B Uncensored (ROCmIQ2_XXS, 384k x2)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
          {
            _launch = true;
            contextWindow = 376832; # 384k per-slot ctx (768k / 2 slots) less 16k output headroom
            id = "qwen4-35b-a3b-gsq-rco";
            input = [
              "text"
              "image"
            ];
            maxTokens = 131072;
            name = "Qwen4 35B-A3B GSQ-RCO (IQ3_XXS, 384k x2)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
          {
            _launch = true;
            contextWindow = 262144; # 256k per-slot ctx (1M / 4 slots)
            id = "qwen4-35b-a3b-gsq-rco-iq2s";
            input = [
              "text"
              "image"
            ];
            maxTokens = 131072;
            name = "Qwen4 35B-A3B GSQ-RCO (IQ2_S, 256k x4)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
        ];
      };

      # Local ExLlamaV3 ROCm server (desktop/configuration/services.nix, port
      # 3953, mutually exclusive with llama-cpp.service on the 7900 XTX).
      # 192k paged Q5 KV (24GB, 1 slot) or 640k paged Q4 KV (16GB, 4 slots).
      "exl3" = {
        api = "openai-completions";
        apiKey = "$LLAMA_API_KEY";
        baseUrl = "http://127.0.0.1:3953/v1";
        models = [
          {
            _launch = true;
            contextWindow = 196608; # 192k paged Q5 KV pool (output cap 128k)
            id = "qwen4-35b-a3b-exl3-24gb";
            input = [
              "text"
              "image"
            ];
            maxTokens = 131072;
            name = "Qwen4 35B-A3B EXL3-24GB (4.0bpw, 192k Q5)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
          {
            _launch = true;
            contextWindow = 655360; # 640k shared paged Q4 KV pool (output cap 128k)
            id = "qwen4-35b-a3b-exl3-16gb";
            input = [
              "text"
              "image"
            ];
            maxTokens = 131072;
            name = "Qwen4 35B-A3B EXL3-16GB (2.67bpw, 640k x4)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
          {
            _launch = true;
            contextWindow = 196608; # 192k paged Q5 KV pool (output cap 128k)
            id = "cyber-frost-35b-exl3-24gb";
            input = [
              "text"
              "image"
            ];
            maxTokens = 131072;
            name = "Cyber-Frost 35B EXL3-24GB (4.0bpw, 192k Q5)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
          {
            _launch = true;
            contextWindow = 655360; # 640k shared paged Q4 KV pool (output cap 128k)
            id = "cyber-frost-35b-exl3-16gb";
            input = [
              "text"
              "image"
            ];
            maxTokens = 131072;
            name = "Cyber-Frost 35B EXL3-16GB (2.67bpw, 640k x4)";
            reasoning = true;
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
        ];
      };

      # NanoGPT (OpenAI-compatible gateway). Like Ollama this is a provider
      # pi does not ship, so endpoint, protocol, auth, and the curated
      # catalog live here; model metadata is projected from nanogptModels
      # above.
      "nano-gpt" = {
        api = "openai-completions";
        apiKey = "$NANOGPT_API_KEY";
        baseUrl = "https://nano-gpt.com/api/v1";
        compat = {
          supportsDeveloperRole = false;
          supportsReasoningEffort = true;
          supportsStore = false;
          maxTokensField = "max_tokens";
        };
        models = nanogptPiModels;
      };

      # The key is named explicitly even though pi ships this provider and
      # resolves OPENROUTER_API_KEY itself: the dashboard lists a provider only
      # when its block carries a resolvable apiKey (or auth.json holds a stored
      # credential) -- ambient env keys are deliberately not consulted for
      # listing. Same variable, so both harnesses authenticate identically.
      openrouter.apiKey = "$OPENROUTER_API_KEY";
      openrouter.models = [
        {
          id = codingModel;
          name = "Pareto Code Router";
          api = "openai-completions";
          reasoning = true;
          input = [ "text" ];
          contextWindow = 2000000;
          maxTokens = 32000;
          compat = {
            supportsDeveloperRole = false;
            thinkingFormat = "openrouter";
          };
          samplingParams.plugins = paretoPlugin;
        }
        # OpenRouter's copy of Union Alpha. It is free and multimodal, but its
        # supported-parameters list has no reasoning field, so no thinking
        # capability is declared; the compat block mirrors the built-in
        # OpenRouter entries so the system prompt travels as `system`.
        {
          id = unionAlpha.openrouterId;
          name = "Union Alpha";
          api = "openai-completions";
          input = [
            "text"
            "image"
          ];
          inherit (unionAlpha) contextWindow maxTokens;
          compat = {
            supportsDeveloperRole = false;
            thinkingFormat = "openrouter";
          };
        }
      ];

      # pi-ai 0.85.1's bundled opencode-go catalog predates Union Alpha, so the
      # free model is upserted by id. `api` also selects the catalog's
      # anthropic-messages baseUrl (https://opencode.ai/zen/go) as the inherited
      # endpoint. The Zen copy is deliberately absent: its free tier only
      # answers requests carrying the OpenCode client's session, which pi does
      # not send.
      # Explicit for the dashboard's listing rule; see the openrouter note.
      "opencode-go".apiKey = "$OPENCODE_API_KEY";
      "opencode-go".models = [
        {
          id = unionAlpha.opencodeId;
          name = "Union Alpha Free";
          api = "anthropic-messages";
          reasoning = true;
          input = [
            "text"
            "image"
          ];
          inherit (unionAlpha) contextWindow maxTokens;
        }
      ];
      # Explicit for the dashboard's listing rule; see the openrouter note.
      "qwen-token-plan-individual".apiKey = "$QWEN_TOKEN_PLAN_API_KEY";
      "qwen-token-plan-individual".models = [
        {
          id = "qwen3.8-flash";
          name = "Qwen3.8 Flash";
          api = "openai-completions";
          reasoning = true;
          input = [
            "text"
            "image"
          ];
          contextWindow = 1000000;
          maxTokens = 131072;
          compat = {
            thinkingFormat = "qwen";
            supportsDeveloperRole = false;
            supportsStore = false;
            supportsReasoningEffort = true;
          };
          thinkingLevelMap = {
            minimal = null;
            low = null;
            medium = null;
            high = "high";
            xhigh = null;
            max = "max";
          };
        }
        {
          id = "deepseek-v4.1-flash";
          name = "DeepSeek V4.1 Flash";
          api = "openai-completions";
          reasoning = true;
          input = [
            "text"
            "image"
          ];
          contextWindow = 1000000;
          maxTokens = 384000;
          compat = {
            thinkingFormat = "qwen";
            supportsDeveloperRole = false;
            supportsStore = false;
            supportsReasoningEffort = true;
          };
          thinkingLevelMap = {
            off = null;
            minimal = null;
            low = null;
            medium = null;
            high = "high";
            xhigh = null;
            max = "max";
          };
        }
      ];
    };
  };

  # XERJ (home/xerj.nix holds the definition): one local daemon on loopback
  # port 9200 with XERJ Query-1 enabled, plus the shared stdio MCP wrapper,
  # memory migration script, and standing guidance. Replaces both zvec-grep
  # and agent-memory.
  xerjMcp = import ./xerj.nix { inherit lib pkgs; };

  # Microsoft's Playwright MCP server, declared once and rendered in each
  # host's shape next to xerj/ripwire. pkgs/playwright-mcp.nix
  # rebuilds the nixpkgs package against a Chromium + chromium-headless-shell
  # browser farm, so Playwright MCP never pulls Firefox or WebKit. The wrapper
  # also turns on `--isolated` unless
  # PLAYWRIGHT_MCP_USER_DATA_DIR is set, so a session starts from an empty
  # in-memory profile and cannot touch the user's real browser profile.
  # `--headless` keeps the same entry usable from a terminal, a desktop
  # launch, and the dsh-web systemd service (no DISPLAY).
  #
  # The argv names the store path rather than relying on PATH: the config is
  # also read by desktop launches and a systemd user service, neither of which
  # is guaranteed to inherit the interactive shell's PATH. Playwright's own
  # default file-access guardrail restricts file access to the server's
  # working directory and blocks file:// navigation; that is a convenience
  # guardrail, not a sandbox boundary.
  pwServerName = "playwright";
  pwArgv = [
    (lib.getExe pkgs.playwright-mcp)
    "--headless"
    "--output-dir"
    "${config.home.homeDirectory}/playwright"
  ];
  # Browser navigation and first paint can outrun the 60s MCP default.
  pwTimeoutMs = 120000;

  # email MCP (the agentic-inbox bridge): one definition shared by the qwen,
  # dsh, and opencode registrations below, the Telegram channel guardrail,
  # and the .dsh/AGENTS.md and opencode/AGENTS.md guardrails, so the bridge
  # path, URL, server name, and send policy stay in one place.
  emailMcp = import ./email-mcp.nix { inherit pkgs; };

  # Google Calendar MCP: one definition shared by the qwen, dsh, and opencode
  # registrations below, so the launcher -- which points the server at the
  # `google-calendar-oauth`
  # sops secret -- and the server name stay in one place. The OAuth tokens it
  # reads live in ~/.config/google-calendar-mcp, preserved on the desktop
  # across the root wipe.
  calendarMcp = import ./google-calendar-mcp.nix { inherit config pkgs; };

  # Viewport computer use: one stdio MCP server for every harness, shared so
  # the server name, argv and standing guidance cannot drift. dsh keeps its
  # native `viewport` plugin; the others get this bridge.
  viewportMcp = import ./viewport-mcp.nix { inherit pkgs; };

  # The Cloudflare CLI (`cf`, pkgs/cf.nix) guidance block: home/cf.nix defines
  # the text once -- `guidance` for host tiers, `guidanceSandbox` for the dsh
  # and opencode sandbox worlds.
  cfCli = import ./cf.nix;

  # The Assisted-by commit trailer rule (home/commit-trailer.nix): defined once
  # and interpolated into the dsh, pi and opencode global AGENTS.md below.
  commitTrailer = import ./commit-trailer.nix;

  # The follow-through rule (home/follow-through.nix): one text shared by the
  # dsh, pi, opencode and qwen global instruction files, so the default --
  # verify, commit atomically, push, deploy after CI -- cannot drift per harness.
  followThrough = import ./follow-through.nix;

  # ripwire's use-when blurb, copied verbatim from the packaged binary's own
  # `ripwire wrap opencode` output (v0.6.10): the CLI-first protocol both
  # harnesses share, since both have a shell tool. Re-derive it the same way
  # (`ripwire wrap opencode`) when bumping ripwire. The RIPWIRE_START/END
  # markers stay per-host, mirroring the ZVEC_GREP block.
  ripwireGuidance = ''
    ## ripwire — deterministic codebase maps (on PATH as `ripwire`)
    Reach for it BEFORE blind grep + whole-file reads. First call ~1s cold; after that warm, ~0.1s.
    - Orient on a task: `ripwire <dir> --for="<task in words>"` — ranked, quality-annotated
      signatures. Paste symbol/file names from the issue verbatim; named mentions get anchored.
    - One task: `--pack-task="<task>" --legend=compact`; before parallel agents: `--plan-lanes=N --task="<goal>"`, then read `lanes[].execution`.
    - Have a stack trace / build error: `ripwire <dir> --from-trace=FILE --legend=compact` (`-` = stdin) —
      paste the error, don't paraphrase it into a query.
    - Who calls X: `--callers=SYM --legend=compact`. "Is it safe to change X?" needs the full blast radius:
      `--impact=SYM --legend=compact` (transitive) plus `--uses=SYM --legend=compact` (every read/write/import site).
    - Apply a whole-symbol edit without a whole-file Read: `--replace-symbol-body=SYM` plus `--edit-payload=FILE|-`
      (or insert-before/after); the receipt carries region, blob_sha, edit_check, tests_to_run + ONE next= — no re-read after it; `--edit-check=SYM --legend=compact` is for a contract question WITHOUT an edit in hand.
    - Before writing a new fn/class/helper: `--exemplar="<what you're writing>" --legend=compact` — duplicates are born on small tasks.
    - Before calling work done: `--quality-delta --legend=compact` (what you made worse), then `--test-gate --legend=compact`.
    - Trust notes: counts marked counts_floor are floors, not totals; a zero means "none found", never "none exists".
    - The commands above ask for the compact legend (terse definitions of only the attributes present); add `--legend=full` when a definition's reasoning is needed: a term you do not recognise, a floor or cap you need explained, a map a human will read.
    Defaults to break (less context is measurably MORE accurate, not just cheaper — code-repair
    accuracy fell 29% -> 3% as context grew 32K -> 256K tokens, LongCodeBench):
    - Do NOT open a file you have not located first: rank with `--for`/`--grep`, then read what it names.
    - Do NOT read a whole file to understand one symbol: `--expand=SYM --legend=compact` gives the body + callee sigs.
    - Do NOT fan reads across several files to learn one thing: `--pack-task="<task>" --legend=compact` is one call.
  '';

  # The upstream package embeds a thin discovery stub at
  # `$out/skills/agent-browser/SKILL.md`; each harness's skill loader only needs
  # a copy under its own root. The one line that does not hold on NixOS is the
  # install command -- there is nothing to install: the CLI is already on PATH
  # via home.packages and Chrome/Chromium comes from home/programs.nix.
  # Replacing that line keeps the package's own name, description, and trigger
  # list version-matched, instead of carrying a parallel hand-written stub that
  # would drift when agent-browser is bumped.
  agentBrowserSkill =
    builtins.replaceStrings
      [ "Install: `npm i -g agent-browser && agent-browser install`" ]
      [
        "Installed by this flake: `agent-browser` is on PATH and Chrome/Chromium is already in the profile. Do not run `npm install -g`, `agent-browser install`, or any nix profile installer; run `agent-browser doctor --json` and report the output if the browser looks missing."
      ]
      (builtins.readFile "${pkgs.agent-browser}/skills/agent-browser/SKILL.md");

  # Cloudflare's security-audit skill (MIT) is a directory bundle: SKILL.md
  # plus domain companions, the report schema, and zero-dependency node
  # validators. It cannot be reproduced from a Nix string the way the
  # agent-browser stub above is, and `npx skills add` would put an unpinned
  # copy outside the flake that the next install silently replaces. Pin the
  # upstream commit instead and bump rev and hash together:
  #
  #   nix-prefetch-url --unpack --type sha256 \
  #     https://github.com/cloudflare/security-audit-skill/archive/<rev>.tar.gz
  #   nix-hash --to-sri --type sha256 <hash>
  #
  # The body only loads on a matching request -- an explicit audit or pen
  # test runs the six-phase workflow, a security question stays
  # guidance-only -- so the catalog entry adds description text, not the
  # ~5k-line bundle, to every session.
  securityAuditSrc = pkgs.fetchFromGitHub {
    owner = "cloudflare";
    repo = "security-audit-skill";
    rev = "c1c8a8c1471069fb0e188eeaff69b8e8db6564a8";
    hash = "sha256-oVVACjotkHvllQGxEP8yWaEt4c3GxT0d909TUM5P3NM=";
  };

  # Copy the bundle out of the fetched tree instead of linking
  # ${securityAuditSrc}/skills/security-audit directly: upstream's MIT
  # LICENSE sits at the repo root, outside the skill directory, and the
  # installed copy should carry the notice with it.
  securityAuditSkill = pkgs.runCommand "security-audit-skill" { } ''
    mkdir -p $out
    cp -r --no-preserve=mode ${securityAuditSrc}/skills/security-audit/. $out/
    cp ${securityAuditSrc}/LICENSE $out/LICENSE
  '';

  # Always-loaded companion to that stub. The skill body is only fetched when
  # the agent loads the skill, so the no-install rule and the snapshot-refresh
  # loop belong in every harness's global instruction file too. The text is the
  # same for dsh, opencode, and pi: agent-browser is a CLI and all three have a
  # shell tool, so there is no harness-specific naming or proxy layer to explain.
  agentBrowserGuidance = ''
    ## Browser automation (agent-browser)

    `agent-browser` is on PATH from this flake and Chrome is already installed;
    do NOT run `npm install -g`, `agent-browser install`, or any nix profile
    installer. The `agent-browser` skill is a discovery stub: before the first
    browser command, load `agent-browser skills get core --full` for the
    version-matched workflow, command reference, and troubleshooting.
    `agent-browser skills list` shows the specialized skills (electron, slack,
    dogfood, webmcp-gen, ...).

    Core loop:
    1. `agent-browser open <url>` — launch and navigate; the daemon keeps the
       session (tabs, cookies, login state) alive between calls.
    2. `agent-browser snapshot -i` — accessibility tree with cheap `@eN` refs.
    3. `agent-browser click @e1` / `fill @e2 "text"` / `get text @e1` /
       `screenshot /abs/path.png`.
    4. Re-run `snapshot -i` after every page change; refs are not stable across
       navigations or DOM updates.

    `agent-browser read <url>` fetches agent-readable text without launching
    Chrome, so prefer it for static/docs pages; reach for the full browser when
    the task needs interaction, login state, or screenshots. Add `--json` when
    parsing output, chain commands with `&&` in one shell call, and run
    `agent-browser close` (or `close --all`) when finished so the daemon does
    not linger. If something looks broken, `agent-browser doctor --json`
    reports Chrome, daemon, and config state; report its output instead of
    installing anything.

    The host also registers Microsoft's Playwright MCP server (isolated,
    headless Chromium; its default file guardrail is scoped to the session
    workspace). Its tools appear directly in opencode and dsh; pi reaches them
    through the `mcp` proxy, so discover them with
    `mcp({ search: "playwright" })`. Prefer it for multi-step interaction when
    an MCP tool is simpler than the shell loop above; the empty in-memory
    profile means it cannot reuse the CLI session's logins.
  '';

  # Nix keys win over whatever pi last wrote, and a settings.json that pi (or a
  # half-finished edit) left unparseable is rebuilt rather than aborting
  # activation.
  piSettingsMerge = pkgs.writeShellScript "pi-settings-merge" ''
    set -eu
    settings="$HOME/.pi/agent/settings.json"
    mkdir -p "$(dirname "$settings")"
    current=$(${pkgs.jq}/bin/jq . "$settings" 2>/dev/null || echo '{}')
    printf '%s' "$current" \
      | ${pkgs.jq}/bin/jq --argjson managed ${lib.escapeShellArg (builtins.toJSON piSettings)} '. * $managed' \
      > "$settings.tmp"
    mv "$settings.tmp" "$settings"
  '';

  # The user-settings routes for dsh's llm-pi-ai adapter. pi-ai ships the
  # `opencode-go`, `qwen-token-plan-individual`, and `openrouter` provider
  # catalogs (endpoint, wire protocol, and model list all come from them), so
  # those routes only carry the display label and credential reference; the
  # secrets stay in /run/secrets and the launchers above export them. Both
  # OpenCode Go subscriptions resolve inside dsh: the routes below name
  # OPENCODE_API_KEY, which follows the runtime choice (`dsh-subscription`
  # writes ~/.dsh/opencode-subscription; DSH_OPENCODE_SUB overrides it for
  # one session), and OPENCODE_API_KEY_2 always names the second. dsh has no
  # credential pool, one reference per route, no automatic rotation, so the
  # choice is the switch. Keeping this a separate store file means the merge
  # below can deep-merge one namespace without restating the rest of the
  # document.
  dshSettings = pkgs.writeText "dsh-settings-managed.yaml" ''
    llm-pi-ai:
      providers:
        opencode-go:
          displayName: OpenCode Go
          # Follows the `dsh-subscription` choice (default: first
          # subscription); OPENCODE_API_KEY_2 always names the second.
          apiKeyEnv: OPENCODE_API_KEY
        # Local Ollama. pi-ai ships no catalog for it, so this route is the
        # whole declaration: protocol, endpoint, and model list. There is no
        # apiKeyEnv on purpose -- Ollama ignores auth, and the Authorization
        # header is the documented placeholder that keeps pi-ai's
        # OpenAI-compatible client from refusing a keyless local route (the
        # credential store stays out of it, and Models-page discovery sends the
        # same header). Metadata mirrors pi's ~/.pi/agent/models.json entries:
        # each tag's max less 10k headroom (160k -> 153600, 262k -> 251904),
        # pi's 16K default output cap, and vision input. Thinking levels follow
        # each tag's own chat template: the base qwen3.8 tags expose off/high/
        # max (`off: none` is how Ollama spells "no thinking" there -- omitting
        # the field means think), while the cyber tag exposes low/medium/xhigh.
        # The MiMo entry below is a local Ollama GGUF import, not a pi mirror.
        ollama:
          displayName: Ollama
          api: openai-completions
          baseURL: http://127.0.0.1:11434/v1
          headers:
            Authorization: Bearer ollama
          reasoning: high
          models:
            - id: qwen3.8:160k
              name: Qwen3.8 27B (160k)
              contextWindow: 153600
              maxTokens: 16384
              input:
                - text
                - image
              reasoningEfforts:
                off: none
                high: high
                max: max
            - id: orcarouter/Qwen3.8-27B-Uncensored:160k
              name: Qwen3.8 27B Uncensored (160k)
              contextWindow: 153600
              maxTokens: 16384
              input:
                - text
                - image
              reasoningEfforts:
                off: none
                high: high
                max: max
            - id: qwen3.8-cyber-iq4xs:262k
              name: Qwen3.8 27B Cyber IQ4_XS (262k)
              contextWindow: 251904
              maxTokens: 16384
              input:
                - text
                - image
              # This tag's template takes low/medium/xhigh only (xhigh is its
              # default) and 500s on the base tags' off/high/max, so declare
              # the three it accepts rather than reusing their map.
              reasoningEfforts:
                low: low
                medium: medium
                xhigh: xhigh
            # MiMo V2.6 Distill is an SFT of Qwen3.5-9B on MiMo agentic data.
            # This Q4_K_M import is text-only (no mmproj projector), so it
            # does not advertise image input the way the qwen3.8 entries do.
            - id: mimo-v2.6-distill-qwen-9b:q4_k_m-262k
              name: MiMo V2.6 Distill Qwen 9B (Q4_K_M, 262k)
              contextWindow: 251904
              maxTokens: 16384
              input:
                - text
              # The template only toggles a boolean `enable_thinking`, not
              # tiered levels: `none` disables it, every enabled label below
              # turns it on, so Ollama accepts all three values.
              reasoningEfforts:
                off: none
                high: high
                max: max
        # llama-server router (desktop/configuration/services.nix); endpoint
        # from llamaBaseUrl (loopback on the desktop, tailnet elsewhere).
        llama-cpp:
          displayName: llama.cpp
          api: openai-completions
          baseURL: ${llamaBaseUrl}
          apiKeyEnv: LLAMA_API_KEY
          reasoning: high
          models:
            - id: qwen4-35b-a3b-rocmfp3
              name: Qwen4 35B-A3B (ROCmFP3, 4.26bpw, 256k)
              contextWindow: 245760
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
            - id: qwen4-35b-a3b-rocmfp4-fast
              name: Qwen4 35B-A3B (ROCmFP4-FAST, 4.68bpw, 128k)
              contextWindow: 114688
              maxTokens: 65536
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
            - id: qwen4-35b-a3b
              name: Qwen4 35B-A3B (UD-Q3_K_XL, 256k)
              contextWindow: 245760
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
            - id: qwen4-35b-a3b-abliterated
              name: Qwen4 35B-A3B Abliterated (ROCmFP4-STRIX_LEAN, 128k)
              contextWindow: 114688
              maxTokens: 65536
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
            - id: qwen4-35b-a3b-uncensored-iq2xxs
              name: Qwen4 35B-A3B Uncensored (ROCmIQ2_XXS, 384k x2)
              contextWindow: 376832
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
            - id: qwen4-35b-a3b-gsq-rco
              name: Qwen4 35B-A3B GSQ-RCO (IQ3_XXS, 384k x2)
              contextWindow: 376832
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
            - id: qwen4-35b-a3b-gsq-rco-iq2s
              name: Qwen4 35B-A3B GSQ-RCO (IQ2_S, 256k x4)
              contextWindow: 262144
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
        exl3:
          displayName: ExLlamaV3 (ROCm)
          api: openai-completions
          baseURL: http://127.0.0.1:3953/v1
          apiKeyEnv: LLAMA_API_KEY
          reasoning: high
          models:
            - id: qwen4-35b-a3b-exl3-24gb
              name: Qwen4 35B-A3B EXL3-24GB (4.0bpw, 192k Q5)
              contextWindow: 196608
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
            - id: qwen4-35b-a3b-exl3-16gb
              name: Qwen4 35B-A3B EXL3-16GB (2.67bpw, 640k x4)
              contextWindow: 655360
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
            - id: cyber-frost-35b-exl3-24gb
              name: Cyber-Frost 35B EXL3-24GB (4.0bpw, 192k Q5)
              contextWindow: 196608
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
            - id: cyber-frost-35b-exl3-16gb
              name: Cyber-Frost 35B EXL3-16GB (2.67bpw, 640k x4)
              contextWindow: 655360
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off: off
                low: low
                high: high
                xhigh: xhigh
        # DeepSeek V4.1 Flash (OpenCode model id `deepseek-flash`) is served by
        # OpenCode Go but is not in pi-ai's bundled `opencode-go` catalog
        # (1.8.0), and a hand-declared model cannot be appended to that route:
        # its models speak three wire protocols, so `models` would have to
        # replace the whole catalog and a route-level `api` would mislabel the
        # anthropic/responses entries. A dedicated single-model route keeps the
        # catalog route intact; the session-header plugin is told about its key
        # in the profile patch. models.dev carries no `deepseek-flash` entry,
        # only the text-only deepseek-v4-flash and the vision
        # deepseek-v4.1-flash / deepseek-v4-flash-vision-exp pair, so an
        # undeclared route would default to text-only and refuse image
        # attachments. The endpoint accepts images for this id, so `input`
        # declares both modalities; the rest mirrors the deepseek-v4-flash
        # sibling (context 1M, output 384k) with dsh's own
        # reasoningEfforts/compat shape.
        opencode-go-deepseek:
          displayName: OpenCode Go (DeepSeek)
          apiKeyEnv: OPENCODE_API_KEY
          api: openai-completions
          baseURL: https://opencode.ai/zen/go/v1
          models:
            - id: deepseek-flash
              name: DeepSeek V4.1 Flash
              contextWindow: 1000000
              maxTokens: 384000
              input:
                - text
                - image
              reasoningEfforts:
                low: low
                high: high
                max: max
              # No supportsDeveloperRole: pi-ai 1.8.0 gives non-OpenAI hosts
              # the `system` role by default.
              compat:
                supportsStore: false
                maxTokensField: max_tokens
                requiresReasoningContentOnAssistantMessages: true
                thinkingFormat: deepseek

        # Union Alpha Free is served by OpenCode Go but missing from pi-ai
        # 1.8.0's bundled catalog. The opencode-go route's catalog speaks
        # three wire protocols, so appending this anthropic-messages model
        # through a `models` list would replace the whole catalog; the
        # dedicated route is the same workaround opencode-go-deepseek uses.
        # pi-ai's anthropic-messages client appends /v1/messages to the
        # built-in catalog's baseURL.
        #
        # models.dev reports reasoning with no advertised
        # effort options, so the offered levels mirror pi-ai's default for the
        # Go catalog's other anthropic models; off stays valueless because not
        # thinking is the absence of the thinking parameter, and minimal maps
        # onto low so an adaptive-thinking endpoint never sees an invalid
        # effort spelling.
        opencode-go-union-alpha:
          displayName: OpenCode Go (Union Alpha)
          apiKeyEnv: OPENCODE_API_KEY
          api: anthropic-messages
          baseURL: https://opencode.ai/zen/go
          models:
            - id: union-alpha
              name: Union Alpha Free
              contextWindow: 262144
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts:
                off:
                minimal: low
                low: low
                medium: medium
                high: high

        # HungerG Free is served by OpenCode Go but absent from pi-ai 1.8.0's
        # bundled catalog, the one dsh 0.2.3-alpha.4 pins. The 1.6.0 snapshot
        # it replaced was generated 2026-11-20 (33 Go ids, hy4-flash-free and
        # iceman-contributor-free among them) and HungerG lands in the
        # gateway's live roster with a 2026-11-24 release date, four days too
        # late. llm-pi-ai has no upsert and the catalog route's models speak
        # three wire protocols, so `models` cannot append to it -- the
        # dedicated single-model route is the same workaround
        # opencode-go-deepseek and opencode-go-union-alpha use.
        #
        # Metadata is the gateway's own /models entry (read 2026-11-25), not
        # models.dev: chat-completions on the openai base, 1M context, 65,536
        # output, text plus still-image input (jpeg/png/gif/webp -- the
        # gateway also admits mp4/quicktime/mkv video, which dsh's model
        # schema has no modality for). `capabilities.reasoning` carries no
        # `effort` array and `effort_updates` is false, so there is no level
        # this route may send; reasoningEfforts stays false rather than
        # inventing one the endpoint never advertised. HungerG still reasons
        # server-side, dsh simply never sends a reasoning_effort parameter.
        # compat mirrors the catalog's other openai-completions Go entries
        # (hy4-flash-free); the deepseek-only requiresReasoningContent /
        # thinkingFormat switches do not apply, this is not a DeepSeek model.
        opencode-go-hungerg:
          displayName: OpenCode Go (HungerG)
          apiKeyEnv: OPENCODE_API_KEY
          api: openai-completions
          baseURL: https://opencode.ai/inference/go/openai/v1
          models:
            - id: hungerg-free
              name: HungerG Free
              contextWindow: 1000000
              maxTokens: 65536
              input:
                - text
                - image
              reasoningEfforts: false
              compat:
                supportsStore: false
                supportsStrictMode: true
                maxTokensField: max_tokens

        # Qwen Cloud Token Plan. The wire protocol and Personal-Edition
        # catalog come from pi-ai's qwen-token-plan-individual provider,
        # keyed from QWEN_TOKEN_PLAN_API_KEY (which `loadKey` exports from
        # the same secret as QWEN_API_KEY, the name pi-ai's ambient
        # discovery looks for). The endpoint needs no pin: pi-ai 1.8.0's
        # catalog default is the live Token Plan host
        # (token-plan.maas.qwencloudapi.com/compatible-mode/v1), moved off
        # the old aliyuncs host -- an explicit `baseURL` here would only
        # restate that default.
        #
        # llm-pi-ai has no upsert: a `models` list replaces the route's
        # catalog, so the installed ids are restated bare (each defaults
        # from its catalog entry). pi-ai 1.8.0's catalog now carries
        # deepseek-v4.1-flash (QwenCloud release 2026-09-13), qwen4-max
        # (the 2026-11-11 preview's id before the rename), and
        # deepseek-v4.1-flash-1017 (2026-10-18) that older snapshots
        # predates, but the list still names them: the deepseek pair's
        # metadata matches the catalog, and qwen4-max declares an output
        # cap (393216) above the catalog's (262144). The compat blocks
        # drop the old `supportsDeveloperRole: false`: pi-ai 1.8.0 gives
        # non-OpenAI hosts the `system` role by default.
        qwen-token-plan-individual:
          displayName: Qwen Cloud (Token Plan)
          apiKeyEnv: QWEN_TOKEN_PLAN_API_KEY
          api: openai-completions
          models:
            - id: qwen4-max
              name: Qwen4 Max
              contextWindow: 1000000
              maxTokens: 393216
              input:
                - text
                - image
              reasoningEfforts:
                low: low
                medium: medium
                xhigh: xhigh
              compat:
                thinkingFormat: qwen
                supportsStore: false
                supportsReasoningEffort: true
            - id: qwen3.8-max
            - id: qwen3.8-flash
            - id: qwen3.7-max
            - id: qwen3.7-plus
            - id: qwen3.6-flash
            - id: glm-5.2
            - id: deepseek-v4-pro
            - id: deepseek-v4-pro-0813
            - id: deepseek-v4-flash-0731
            - id: deepseek-v4.1-flash
              name: DeepSeek V4.1 Flash
              contextWindow: 1000000
              maxTokens: 384000
              input:
                - text
                - image
              # Omit off: dsh's reasoningEfforts key means selectable;
              # absent resolves to thinkingLevelMap.off = null (unsupported),
              # matching pi-ai's deepseek catalog, while an explicit empty
              # off: would declare off selectable and send nothing.
              reasoningEfforts:
                high: high
                max: max
              compat:
                thinkingFormat: qwen
                supportsStore: false
                supportsReasoningEffort: true
            - id: deepseek-v4.1-flash-1017
              name: DeepSeek V4.1 Flash 1017
              contextWindow: 1000000
              maxTokens: 384000
              input:
                - text
                - image
              reasoningEfforts:
                high: high
                max: max
              compat:
                thinkingFormat: qwen
                supportsStore: false
                supportsReasoningEffort: true

        # OpenRouter's full installed catalog (392 openai-completions plus 20
        # anthropic-messages models at pi-ai 1.8.0), keyed from
        # OPENROUTER_API_KEY, which `loadKey` exports from the
        # `openrouter-api-key` sops secret.
        #
        # `openrouter/pareto-code` is deliberately not declared even though
        # opencode and pi both select it: the Pareto router's price/capability
        # floor travels in a request-body `plugins` entry, and dsh's pi-ai
        # profile exposes no field that reaches the request body (only
        # headers, compat switches, and the like). Without that plugin the
        # router picks the strongest available coder -- the expensive end --
        # so leaving it out is the safe default; the catalog's
        # `openrouter/auto` remains available as an ordinary router.
        openrouter:
          displayName: OpenRouter
          apiKeyEnv: OPENROUTER_API_KEY

        # Gemini Platform (formerly Vertex AI). pi-ai's built-in google-vertex
        # catalog supplies the models (14 at pi-ai 1.8.0); with
        # no `models` key this stays an upsert onto that catalog, like the
        # openrouter row above. GOOGLE_CLOUD_API_KEY is exported by `loadKey`
        # from the `gemini-platform-api-key` sops secret; it travels as the
        # x-goog-api-key header.
        #
        # pi-ai's catalog baseUrl carries a {location} placeholder it never
        # substitutes, so left alone the request goes to the express path
        # (/v1/publishers/google/models/<model>), which resolves to the API
        # key's own region -- us-central1 for this key -- where the Gemini 4
        # models are not served (404 "not found or your project does not have
        # access"). dshSettingsMerge below therefore adds a project-scoped
        # baseURL from the `gemini-platform-project` sops secret at activation
        # time; it cannot live in this static fragment because the project is
        # not allowed in the store. A baseURL naming an API version also tells
        # pi-ai's genai client not to prepend project/location itself.
        google-vertex:
          displayName: Gemini Platform (Vertex AI)
          apiKeyEnv: GOOGLE_CLOUD_API_KEY

        # Google AI Studio (the Gemini API), pi-ai's built-in `google`
        # catalog: 24 models at pi-ai 1.8.0, served from
        # generativelanguage.googleapis.com/v1beta, so no baseURL or project
        # is involved. GEMINI_API_KEY is exported by `loadKey` from the
        # `google-aistudio-api-key` sops secret, and it is a separate
        # credential from the Gemini Platform key -- AI Studio keys do not
        # authenticate against aiplatform.
        google:
          displayName: Google AI Studio (Gemini API)
          apiKeyEnv: GEMINI_API_KEY

        # Union Alpha on OpenRouter. pi-ai 1.8.0's installed catalog still
        # predates it, and neither way of extending that route works: a
        # `models` list would replace all 412 catalog entries, and
        # `modelOverrides` refuses an id the catalog does not describe. The
        # dedicated route is the same workaround as above. pi-ai detects
        # openrouter.ai from the baseURL, so
        # the wire compatibility (developer role, thinking format, usage
        # streaming) needs no compat block. OpenRouter's copy advertises no
        # reasoning parameter, unlike the OpenCode Go route, so it is declared
        # non-reasoning.
        openrouter-union-alpha:
          displayName: OpenRouter (Union Alpha)
          apiKeyEnv: OPENROUTER_API_KEY
          api: openai-completions
          baseURL: https://openrouter.ai/api/v1
          models:
            - id: stealth/union-alpha
              name: Union Alpha
              contextWindow: 262144
              maxTokens: 131072
              input:
                - text
                - image
              reasoningEfforts: false

        # NanoGPT's OpenAI-compatible gateway. Not a pi-ai catalog route, so
        # this profile is the whole declaration: endpoint, protocol, credential
        # reference, compat, and the curated model list (nanogptModels above,
        # projected to YAML by nanogptDshModelsYaml). The compat block mirrors
        # pi's models.json minus the developer-role switch -- pi-ai cannot
        # recognise the endpoint, so `store` and the max_completion_tokens
        # spelling would otherwise reach a gateway shaped like classic
        # chat-completions, but pi-ai 1.8.0 already gives non-OpenAI hosts the
        # `system` role by default.
        nano-gpt:
          displayName: NanoGPT
          apiKeyEnv: NANOGPT_API_KEY
          api: openai-completions
          baseURL: https://nano-gpt.com/api/v1
          compat:
            supportsStore: false
            supportsReasoningEffort: true
            maxTokensField: max_tokens
    ${nanogptDshModelsYaml}
  '';

  # settings.yaml is dsh's live user-overrides document: the Models page and the
  # onboarding/permission toggles write it, and dsh hot-reloads external edits.
  # So it cannot be a read-only store symlink any more than pi's settings.json
  # can; merge the managed namespace into it instead, preserving every key dsh
  # wrote. An unparseable document (a half-finished hand edit) is backed up
  # rather than silently overwritten, then rebuilt from the managed keys.
  dshSettingsMerge = pkgs.writeShellScript "dsh-settings-merge" ''
    set -eu
    settings="$HOME/.dsh/settings.yaml"
    mkdir -p "$HOME/.dsh"
    if [ -s "$settings" ] && ! ${pkgs.yq-go}/bin/yq -e '.' "$settings" >/dev/null 2>&1; then
      cp "$settings" "$settings.invalid"
      printf '{}\n' > "$settings"
    fi
    if [ ! -s "$settings" ]; then
      printf '{}\n' > "$settings"
    fi
    ${pkgs.yq-go}/bin/yq -i ". * load(\"${dshSettings}\")" "$settings"

    # Gemini Platform's project-scoped baseURL. The project is a sops secret,
    # so it is resolved here (sops-install-secrets is ordered before the
    # home-manager activation) rather than baked into the managed fragment.
    # Without the secret -- a host with no sops secrets mounted -- the route
    # keeps pi-ai's catalog baseURL, which is the express endpoint.
    vp_project=/run/secrets/gemini-platform-project
    if [ -r "$vp_project" ]; then
      vp_project=$(cat "$vp_project")
    else
      vp_project=""
    fi
    if [ -n "$vp_project" ]; then
      vp_base="https://aiplatform.googleapis.com/v1/projects/$vp_project/locations/${geminiPlatformLocation}"
      VP_BASE="$vp_base" ${pkgs.yq-go}/bin/yq -i \
        '.llm-pi-ai.providers."google-vertex".baseURL = strenv(VP_BASE)' "$settings"
    else
      ${pkgs.yq-go}/bin/yq -i 'del(.llm-pi-ai.providers."google-vertex".baseURL)' "$settings"
    fi
  '';

  # dsh-tui's first-run wizard is gated by ~/.dsh-tui/onboarding.json, a pref
  # file the TUI writes when the wizard is finished (it is deliberately not a
  # cordis config row). These hosts have already been through the guide, so pin
  # the completed record on activation: a freshly copied profile must not replay
  # it. Keep it a real file rather than a store symlink so a future wizard
  # revision can still stamp a newer version, and leave an existing newer
  # completion alone.
  dshTuiOnboarding = pkgs.writeShellScript "dsh-tui-onboarding" ''
    set -eu
    state="$HOME/.dsh-tui/onboarding.json"
    if [ ! -s "$state" ] || ! ${pkgs.jq}/bin/jq -e '.completed == true and (.version // 0) >= 1' "$state" >/dev/null 2>&1; then
      mkdir -p "$(dirname "$state")"
      printf '{\n  "completed": true,\n  "version": 1\n}\n' > "$state"
    fi
  '';

  # opencode's v2 CLI settings document (`cli.json`) is written by the TUI itself
  # -- Ctrl+P "Open settings", and the thinking toggle migrated out of v1's
  # state -- so it cannot become a read-only store symlink the way opencode.json
  # still is. Merge the managed keys in, Nix winning, the same treatment pi's
  # settings.json gets. Only the thinking default is managed: `session.thinking
  # = "hide"` is the config-level form of the v1 `/thinking` toggle, so reasoning
  # blocks stay out of the transcript while every other key the TUI writes
  # (theme, tabs, ...) survives an activation.
  opencodeCliSettings = {
    "$schema" = "https://opencode.ai/v2/cli.json";
    session.thinking = "hide";
  };

  opencodeCliSettingsMerge = pkgs.writeShellScript "opencode-cli-settings-merge" ''
    set -eu
    settings="$HOME/.config/opencode/cli.json"
    mkdir -p "$(dirname "$settings")"
    current=$(${pkgs.jq}/bin/jq . "$settings" 2>/dev/null || echo '{}')
    printf '%s' "$current" \
      | ${pkgs.jq}/bin/jq --argjson managed ${lib.escapeShellArg (builtins.toJSON opencodeCliSettings)} '. * $managed' \
      > "$settings.tmp"
    mv "$settings.tmp" "$settings"
  '';

  # ~/.qwen/settings.json is the same kind of live document (/auth, /model and
  # the theme picker write it), so the managed catalog and MCP fleet are
  # merged in, Nix keys winning, rather than symlinked. `mcpServers` merges
  # per server, so a server the user added with `qwen mcp add` survives;
  # each `modelProviders.<protocol>` list is an array and jq's `*` replaces
  # arrays wholesale, which is what retires the old catalog entries.
  qwenSettingsMerge = pkgs.writeShellScript "qwen-settings-merge" ''
    set -eu
    settings="$HOME/.qwen/settings.json"
    mkdir -p "$(dirname "$settings")"
    current=$(${pkgs.jq}/bin/jq . "$settings" 2>/dev/null || echo '{}')
    printf '%s' "$current" \
      | ${pkgs.jq}/bin/jq --argjson managed ${lib.escapeShellArg (builtins.toJSON qwenSettings)} '. * $managed' \
      > "$settings.tmp"
    mv "$settings.tmp" "$settings"
  '';

  # Antigravity CLI's MCP registry: ~/.gemini/config/mcp_config.json, the
  # Claude-style `mcpServers` map shared by the App, the IDE and the CLI
  # (antigravity.google/docs/mcp). Rendered from the same values the other
  # harnesses read, so a server cannot drift between them, and symlinked
  # read-only below -- `agy mcp add/remove` edits that file in place, and
  # keeping it out of reach is the point of declaring it here.
  #
  # agy's shape differs from dsh's in three places worth knowing when editing
  # this: a remote server is a Streamable HTTP `serverUrl` (`httpUrl`, which
  # dsh and opencode accept, is explicitly unsupported), timeouts are in
  # seconds and bound both the connect and every tool call, and MCP tools are
  # lazy by default -- `tools.<name>.eager` is agy's spelling of the intent
  # behind dsh's alwaysLoadTools row, buying the search tool a direct
  # `mcp_<server>_<tool>` call instead of a schema-file read plus
  # call_mcp_tool.
  agyMcpConfig = pkgs.writeText "agy-mcp_config.json" (
    builtins.toJSON {
      mcpServers = {
        ${xerjMcp.name} = {
          command = xerjMcp.launcher;
          timeoutSeconds = xerjMcp.timeoutMs / 1000;
          tools = {
            xerj_search.eager = true;
            xerj_memory_recall.eager = true;
            xerj_memory_store.eager = true;
          };
        };

        # Same stdio server as the opencode/pi rows: each session spawns
        # `ripwire --mcp`, which manages its own warm index cache.
        ripwire = {
          command = "ripwire";
          args = [ "--mcp" ];
        };

        ${pwServerName} = {
          command = builtins.head pwArgv;
          args = builtins.tail pwArgv;
          timeoutSeconds = pwTimeoutMs / 1000;
        };

        # The bridge exports the `email-api-key` sops secret itself (see
        # home/email-mcp.nix), so no credential enters this file.
        ${emailMcp.name} = {
          command = emailMcp.runner;
          args = [
            emailMcp.bridge
            "--url"
            emailMcp.url
          ];
          timeoutSeconds = 180;
        };

        ${calendarMcp.name} = {
          command = calendarMcp.launcher;
          timeoutSeconds = 180;
        };
      }
      // lib.optionalAttrs hasViewportMcp {
        ${viewportMcp.name} = {
          command = builtins.head viewportMcp.argv;
          args = builtins.tail viewportMcp.argv;
          # Typing is a batch of up to 4000 control messages against a
          # five-minute server budget.
          timeoutSeconds = viewportMcp.timeoutMs / 1000;
        };
      };
    }
  );

  # Model metadata projected from qwenProvider, nanogptModels, and piModels so
  # Hermes shares the same curated cloud and local catalogs as opencode, pi,
  # and dsh.
  projectPiProviderModels =
    models:
    builtins.listToAttrs (
      map (model: {
        name = model.id;
        value = {
          context_length = model.contextWindow;
          supports_reasoning = model.reasoning or false;
          supports_tools = true;
          supports_vision = builtins.elem "image" (model.input or [ ]);
        };
      }) models
    );

  hermesProviderModels = {
    qwen-token-plan = lib.mapAttrs (_: model: {
      context_length = model.limit.context;
      supports_reasoning = model.reasoning or false;
      supports_tools = model.tool_call or false;
      supports_vision = builtins.elem "image" (model.modalities.input or [ ]);
    }) qwenProvider.qwen.models;

    nanogpt = builtins.listToAttrs (
      map (model: {
        name = model.id;
        value = {
          context_length = model.context;
          supports_reasoning = model.efforts != [ ];
          supports_tools = model.tool_call;
          supports_vision = model.vision;
        };
      }) nanogptModels
    );

    llama-cpp = projectPiProviderModels piModels.providers.llama-cpp.models;
    exl3 = projectPiProviderModels piModels.providers.exl3.models;
    ollama = projectPiProviderModels piModels.providers.ollama.models;
  };

  hermesProviders = {
    qwen-token-plan = {
      name = "Qwen Cloud (Token Plan)";
      api = "https://token-plan.ap-southeast-1.maas.aliyuncs.com/apps/anthropic/v1";
      key_env = "QWEN_TOKEN_PLAN_API_KEY";
      transport = "anthropic_messages";
      discover_models = false;
      models = hermesProviderModels.qwen-token-plan;
    };

    nano-gpt = {
      name = "NanoGPT";
      api = "https://nano-gpt.com/api/v1";
      key_env = "NANOGPT_API_KEY";
      transport = "chat_completions";
      discover_models = false;
      models = hermesProviderModels.nanogpt;
    };

    llama-cpp = {
      name = "llama.cpp (Local)";
      api = llamaBaseUrl;
      key_env = "LLAMA_API_KEY";
      transport = "chat_completions";
      discover_models = false;
      # Over Tailscale (nixos-server -> nixos-desktop) Hermes treats the URL as
      # remote and applies the 180s default instead of the 900s local ceiling;
      # set both explicitly so cold model loads and long prefills don't time out.
      request_timeout_seconds = 900;
      stale_timeout_seconds = 900;
      models = hermesProviderModels.llama-cpp;
    };

    gemini-prepaid = {
      name = "Gemini (Prepaid)";
      api = "https://generativelanguage.googleapis.com/v1beta/openai";
      key_env = "GEMINI_API_KEY";
      transport = "chat_completions";
      discover_models = true;
    };

    # Project-scoped endpoint is substituted at activation time from
    # /run/secrets/gemini-platform-project (hermesGeminiPostpaid below) so the
    # project ID never enters the Nix store.
    gemini-postpaid = {
      name = "Gemini (Postpaid)";
      api = "https://aiplatform.googleapis.com/v1beta1/projects/placeholder/locations/${geminiPlatformLocation}/endpoints/openapi";
      key_env = "GOOGLE_CLOUD_API_KEY";
      transport = "chat_completions";
      discover_models = true;
    };
  }
  // lib.optionalAttrs isDesktop {
    exl3 = {
      name = "EXL3 (Local)";
      api = piModels.providers.exl3.baseUrl;
      key_env = "LLAMA_API_KEY";
      transport = "chat_completions";
      discover_models = false;
      request_timeout_seconds = 900;
      stale_timeout_seconds = 900;
      models = hermesProviderModels.exl3;
    };

    ollama = {
      name = "Ollama (Local)";
      api = piModels.providers.ollama.baseUrl;
      api_key = "ollama";
      transport = "chat_completions";
      discover_models = false;
      request_timeout_seconds = 900;
      stale_timeout_seconds = 900;
      models = hermesProviderModels.ollama;
    };
  };
in
{
  home = {
    packages = [
      # Google's Antigravity CLI (`agy`, pkgs/antigravity-cli.nix). Left
      # unwrapped, unlike opencode and dsh: agy signs in as the Antigravity
      # account in the browser and keeps that credential under
      # ~/.gemini/antigravity-cli, so exporting the agent keys into its
      # environment would only offer a pay-per-token path off the subscription
      # the CLI is installed for.
      pkgs.antigravity-cli
      opencode
      pi
      dshInstalled
      dshSubscription
    ]
    ++ lib.optionals (!isHeadless) [
      opencode-desktop-beta
    ]
    ++ lib.optionals isDesktop [
      # The dashboard's own CLI (`pi-dashboard status|open|pair|api`). The
      # service below execs it from its store path, so the unit works without
      # this entry -- but pairing a device and reading status are user-facing
      # commands and need it on PATH.
      piDashboard
    ]
    ++ lib.optionals hasDshWeb [
      dshWebUrl
    ];

    # Nested rather than three top-level `activation.` keys: statix's
    # repeated-keys lint flags the flat form once the third entry lands.
    activation = {
      # Pi's settings.json is mutable state — `/settings` and the model picker
      # write to it — so it cannot be a read-only store symlink like opencode's
      # config. Merge instead, nix keys winning.
      piSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${piSettingsMerge}
      '';

      # The dashboard's config.json is the same kind of live document (the
      # settings UI writes ports, spawn strategy, auth). Admission of the
      # tailnet origin is the only thing Nix owns in it.
      piDashboardHosts = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${piDashboardConfigMerge}
      '';

      # opencode's cli.json is the same kind of live document (see the
      # opencodeCliSettings comment above): the TUI writes it, so the managed
      # keys are merged in rather than symlinked.
      opencodeCliSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${opencodeCliSettingsMerge}
      '';

      # qwen's settings.json is the same kind of live document; the managed
      # model catalog and MCP servers are merged in after the TUI has had a
      # chance to write it.
      qwenSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${qwenSettingsMerge}
      '';

      # dsh's settings.yaml is the same kind of live document (onboarding, chat
      # prefs, permission preset, Models page), so it gets the same merge
      # treatment: Nix owns only the llm-pi-ai OpenCode Go route.
      dshSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${dshSettingsMerge}
      '';

      # Keep dsh-tui's first-run wizard marked done across profile copies.
      dshTuiOnboarding = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${dshTuiOnboarding}
      '';

      # One-shot cleanup after dropping the CrofAI provider from the managed
      # fragment above: the merge only adds and overrides keys, so the route
      # an earlier activation wrote into the live document would linger.
      # Ordered after dshSettings, which validates and rebuilds the document;
      # `del` on the missing key is a no-op.
      dshCrofCleanup = lib.hm.dag.entryAfter [ "writeBoundary" "dshSettings" ] ''
        run ${pkgs.yq-go}/bin/yq -i 'del(.llm-pi-ai.providers.crofai)' "$HOME/.dsh/settings.yaml"
      '';

      # Patch Hermes's `gemini-postpaid` provider URL with the sops-managed
      # Gemini Platform project ID after hermesAgentSetup merges config.yaml.
      hermesGeminiPostpaid = lib.mkIf (isDesktop || isServer) (
        lib.hm.dag.entryAfter [ "writeBoundary" "hermesAgentSetup" ] ''
          cfg="$HOME/.hermes/config.yaml"
          vp_project=/run/secrets/gemini-platform-project
          if [ -f "$cfg" ]; then
            if [ -r "$vp_project" ]; then
              vp_base="https://aiplatform.googleapis.com/v1beta1/projects/$(cat "$vp_project")/locations/${geminiPlatformLocation}/endpoints/openapi"
              VP_BASE="$vp_base" run ${pkgs.yq-go}/bin/yq -i \
                '.providers."gemini-postpaid".api = strenv(VP_BASE)' "$cfg"
            else
              run ${pkgs.yq-go}/bin/yq -i 'del(.providers."gemini-postpaid")' "$cfg"
            fi
          fi
        ''
      );

      # One-shot cleanup after switching llama-cpp from a static placeholder
      # Authorization header to apiKeyEnv = LLAMA_API_KEY: the additive merge
      # leaves the old headers block behind, and dsh's profile import carries
      # it into writable cordis.patch.yml files where it overrides apiKeyEnv.
      dshLlamaHeadersCleanup = lib.hm.dag.entryAfter [ "writeBoundary" "dshSettings" ] ''
        run ${pkgs.yq-go}/bin/yq -i 'del(.llm-pi-ai.providers."llama-cpp".headers)' "$HOME/.dsh/settings.yaml"
        for patch in "$HOME/.dsh/profiles/web/cordis.patch.yml" "$HOME/.dsh/profiles/dsh-tui/cordis.patch.yml"; do
          if [ -f "$patch" ] && [ ! -L "$patch" ]; then
            run ${pkgs.yq-go}/bin/yq -i '(.[] | select(.name == "@deepseek-ai/dsh-llm-pi-ai") | .config.providers."llama-cpp") |= del(.headers)' "$patch"
          fi
        done
      '';

      # One-shot cleanup after dropping the nono provider: the old activation
      # copied this module into $DSH_HOME, which home-manager does not manage
      # and therefore does not remove when the provider goes away.
      dshNonoCleanup = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${pkgs.coreutils}/bin/rm -f "$HOME/.dsh/profiles/nono/index.mjs"
        run ${pkgs.coreutils}/bin/rmdir "$HOME/.dsh/profiles/nono" 2>/dev/null || true
      '';

      # One-shot cleanup after removing OpenSandbox: dsh's plugin manager owns
      # the web profile's package.json, so Nix cannot drop the bundle itself.
      # Delete the dependency and its bundle row, then the installed module.
      # Guarded: the plugin may never have been installed on this host.
      dshOpenSandboxCleanup = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if [ -f "$HOME/.dsh/profiles/web/package.json" ]; then
          run ${pkgs.yq-go}/bin/yq -i 'del(.dependencies."@codebam/dsh-opensandbox") | del(.dsh.profile.bundles[] | select(. == "@codebam/dsh-opensandbox"))' "$HOME/.dsh/profiles/web/package.json"
        fi
        run ${pkgs.coreutils}/bin/rm -rf "$HOME/.dsh/profiles/web/node_modules/@codebam/dsh-opensandbox"
        run ${pkgs.coreutils}/bin/rm -rf "$HOME/.dsh/profiles/opensandbox"
      '';

      # @codebam/dsh-tool-nu is published from its own repository, pinned in
      # pkgs/dsh-tool-nu.nix. Copy it into $DSH_HOME rather than symlinking:
      # Node resolves a module through its symlink target, so a symlinked
      # module would look for @deepseek-ai/* next to the store directory
      # instead of the profile's node_modules. Same gate as the profile patch
      # it rides with (desktop and laptop).
      dshToolNu = lib.mkIf hasInteractiveDsh (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${pkgs.coreutils}/bin/install -d -m 0755 "$HOME/.dsh/profiles/tool-nu"
          run ${pkgs.coreutils}/bin/cp -f ${pkgs.dsh-tool-nu}/lib/dsh-tool-nu/index.mjs "$HOME/.dsh/profiles/tool-nu/index.mjs"
          # cp -r copies the store source directory's 0555 mode onto the
          # destination, so repair an older copied tree before replacing it.
          run ${pkgs.coreutils}/bin/chmod -R u+w "$HOME/.dsh/profiles/tool-nu/src" 2>/dev/null || true
          run ${pkgs.coreutils}/bin/rm -rf "$HOME/.dsh/profiles/tool-nu/src"
          run ${pkgs.coreutils}/bin/cp -r ${pkgs.dsh-tool-nu}/lib/dsh-tool-nu/src "$HOME/.dsh/profiles/tool-nu/src"
          run ${pkgs.coreutils}/bin/chmod -R u+w "$HOME/.dsh/profiles/tool-nu/src"
          run ${pkgs.coreutils}/bin/cp -f ${pkgs.dsh-tool-nu}/lib/dsh-tool-nu/package.json "$HOME/.dsh/profiles/tool-nu/package.json"
          run ${pkgs.coreutils}/bin/rm -f "$HOME/.dsh/profiles/tool-nu/node_modules"
          run ${pkgs.coreutils}/bin/ln -sfn "$HOME/.dsh/profiles/node_modules" "$HOME/.dsh/profiles/tool-nu/node_modules"
        ''
      );

      # @codebam/dsh-tool-viewport is published from its own repository,
      # pinned in pkgs/dsh-tool-viewport.nix. Copy it into $DSH_HOME rather
      # than symlinking, for the same Node module-resolution reason as above.
      dshToolViewport = lib.mkIf hasDshViewport (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${pkgs.coreutils}/bin/install -d -m 0755 "$HOME/.dsh/profiles/viewport-tool"
          run ${pkgs.coreutils}/bin/cp -f ${pkgs.dsh-tool-viewport}/lib/dsh-tool-viewport/index.mjs "$HOME/.dsh/profiles/viewport-tool/index.mjs"
          # cp -r copies the store source directory's 0555 mode onto the
          # destination, so repair an older copied tree before replacing it.
          run ${pkgs.coreutils}/bin/chmod -R u+w "$HOME/.dsh/profiles/viewport-tool/src" 2>/dev/null || true
          run ${pkgs.coreutils}/bin/rm -rf "$HOME/.dsh/profiles/viewport-tool/src"
          run ${pkgs.coreutils}/bin/cp -r ${pkgs.dsh-tool-viewport}/lib/dsh-tool-viewport/src "$HOME/.dsh/profiles/viewport-tool/src"
          run ${pkgs.coreutils}/bin/chmod -R u+w "$HOME/.dsh/profiles/viewport-tool/src"
          run ${pkgs.coreutils}/bin/cp -f ${pkgs.dsh-tool-viewport}/lib/dsh-tool-viewport/package.json "$HOME/.dsh/profiles/viewport-tool/package.json"
          run ${pkgs.coreutils}/bin/rm -f "$HOME/.dsh/profiles/viewport-tool/node_modules"
          run ${pkgs.coreutils}/bin/ln -sfn "$HOME/.dsh/profiles/node_modules" "$HOME/.dsh/profiles/viewport-tool/node_modules"
        ''
      );

      # @xmanrui/dsh-im (pkgs/dsh-im.nix): the multi-channel IM bridge.
      # Staged into the web profile's node_modules and registered in its
      # manifest the same way `dsh plugin --profile web add -w` would, but
      # from the store: no pnpm, no network, and a pinned npm lockfile.
      # Channel credentials are bound per bot in the web UI and never live
      # in this repo. Desktop-only -- that is where dsh-web runs.
      dshImPlugin = lib.mkIf isDesktop (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          profile="$HOME/.dsh/profiles/web"
          target="$profile/node_modules/@xmanrui/dsh-im"
          run ${pkgs.coreutils}/bin/install -d -m 0755 "$profile/node_modules/@xmanrui"
          run ${pkgs.coreutils}/bin/chmod -R u+w "$target" 2>/dev/null || true
          run ${pkgs.coreutils}/bin/rm -rf "$target"
          run ${pkgs.coreutils}/bin/cp -r ${pkgs.dsh-im}/lib/node_modules/@xmanrui/dsh-im "$target"
          run ${pkgs.coreutils}/bin/chmod -R u+w "$target"
          if [ -f "$profile/package.json" ]; then
            run ${pkgs.yq-go}/bin/yq -i \
              '.dependencies."@xmanrui/dsh-im" = "${pkgs.dsh-im.version}" | .dsh.profile.bundles += ["@xmanrui/dsh-im"] | .dsh.profile.bundles |= unique' \
              "$profile/package.json"
          fi
        ''
      );
    };

    # models.json, unlike settings.json, is user-authored config that pi only
    # reads, so it can be a plain store symlink.
    #
    # Nested rather than repeated top-level `file.` keys: statix's
    # repeated-keys lint flags the flat form once the third entry lands, the
    # same reason the opencode config below sits under one `xdg.configFile`.
    file = {
      ".pi/agent/models.json".text = builtins.toJSON piModels;

      # agy's MCP fleet, rendered above. Read-only on purpose: `agy mcp add`
      # rewrites this file in place, so a store symlink makes the declaration
      # the single source of truth. A file left by the installer (the CLI's
      # global config dir is shared with the App and IDE) is moved aside to
      # mcp_config.json.hm-backup by the flake's backupFileExtension.
      ".gemini/config/mcp_config.json".source = agyMcpConfig;

      # Declarative global rules plugin for Antigravity CLI (`agy`).
      # Discovered automatically from `~/.gemini/config/plugins/` and enabled
      # by default; mirrors the shared follow-through and commit-trailer rules
      # that pi, dsh, opencode, and qwen receive above/below.
      ".gemini/config/plugins/nixos-rules/plugin.json".text = builtins.toJSON {
        name = "nixos-rules";
        version = "0.1.0";
        description = "Declarative global agent rules managed by the NixOS flake.";
      };
      ".gemini/config/plugins/nixos-rules/rules/AGENTS.md".text = ''
        ${followThrough.guidance}

        ${commitTrailer.guidance}
      '';

      # Declarative rules for Claude Code (~/.claude/rules/ is loaded on every
      # session without touching hand-written ~/.claude/CLAUDE.md, so `/memory`
      # keeps working).
      ".claude/rules/follow-through.md".text = followThrough.guidance;

      # The same version-matched discovery stub for the two non-opencode roots:
      # pi scans `~/.pi/agent/skills` and dsh scans `~/.dsh/skills`. opencode's
      # copy lives under xdg.configFile below.
      ".pi/agent/skills/agent-browser/SKILL.md".text = agentBrowserSkill;
      ".dsh/skills/agent-browser/SKILL.md".text = agentBrowserSkill;

      # Cloudflare's security-audit bundle in dsh's user skill root
      # (`~/.dsh/skills`, rank 400). The target is a symlink to the bundle;
      # dsh's provider follows symlinked entries when it scans.
      ".dsh/skills/security-audit".source = securityAuditSkill;

      # dsh-im's Telegram bot config. The token itself is never stored here:
      # it comes from the qwen-bot-telegram-key sops secret via the credential
      # ref exported by loadDshImKeys. The allowlist matches the old Qwen
      # channel, which this replaces.
      ".dsh/integrations/dsh-telegram/config.json".text = builtins.toJSON {
        version = 1;
        bots = [
          {
            botId = "telegram_0cf592520bda08a127119d35";
            platformId = "codebamHermesBot";
            tokenRef = "DSH_TELEGRAM_BOT_TOKEN_0CF592520BDA08A127119D35";
            name = "codebamHermesBot";
            username = "codebamHermesBot";
            createdAt = "2026-11-23T00:00:00Z";
            accessMode = "private-allowlist";
            allowedUsers = [ "69148517" ];
          }
        ];
      };

      # pi's global context file (docs/usage.md: "Context Files"). pi is one
      # of `zg --install`'s targets since 0.3.0, but its installer writes a
      # direct MCP entry, not this adapter's lazy proxy -- so this is the
      # shared guidance above plus a hand-written
      # header for the one thing that differs: under the adapter the tools are
      # behind the `mcp` proxy and lazy, so they are NOT in pi's tool list when a
      # session starts, and the verbatim "when it is listed by the current host"
      # would otherwise send pi straight to native rg.
      #
      # `directTools = true` on the server entry would register them as ordinary
      # pi tools and make this header unnecessary, at the cost of their schemas
      # sitting in context every session -- the thing the adapter exists to avoid.
      #
      # Like models.json this is a file pi only reads, so a plain store symlink is
      # right. If a hand-written ~/.pi/agent/AGENTS.md ever appears first,
      # activation fails loudly rather than clobbering it: merge it in, or set
      # `force = true`.
      #
      # Caveat: the adapter itself is ambient, not declared here -- it came from
      # `pi install npm:pi-mcp-adapter` into ~/.pi/agent/npm, alongside the other
      # extensions. Point a fresh machine at this config without installing it and
      # pi is handed instructions for a tool it does not have.
      ".pi/agent/AGENTS.md".text = ''
        ${followThrough.guidance}

        <!-- XERJ_START -->
        ## XERJ is an MCP server here, not a tool list

        pi reaches XERJ through pi-mcp-adapter's single `mcp` proxy tool, and that server is lazy: none of its tools appear in the tool list at session start.

        - Discover: `mcp({ search: "xerj" })` — "search", "memory", "recall", "facts", and "brain" find it too.
        - Parameters: `mcp({ describe: "mcp__xerj__xerj_search" })` (or `mcp__xerj__xerj_memory_recall`).
        - Call: `mcp({ tool: "mcp__xerj__xerj_search", args: { query: "…" } })`.
        - The first call connects and starts the stdio wrapper against the local `xerj` daemon, so judge availability after it rather than from the empty initial tool list.

        ${xerjMcp.guidanceMcp}
        <!-- XERJ_END -->
        <!-- RIPWIRE_START -->
        ## ripwire is a CLI first, MCP server second here

        ripwire is on PATH. Prefer the CLI forms in the block below via Bash —
        they cost no context until invoked.

        The MCP server (`ripwire --mcp`, registered in ~/.config/mcp/mcp.json)
        is the warm-index alternative, reached through pi-mcp-adapter's single
        `mcp` proxy tool exactly like XERJ above: `mcp({ search: "ripwire" })`
        to discover, then `mcp({ tool: "ripwire_<verb>", args: { path: "/absolute/path", ... } })`
        (verbs include `for`, `explore`, `impact`, `find_symbol`, `quality_delta`).
        The first call connects and starts the stdio bootstrap, so judge
        availability after it rather than from the empty initial tool list.

        ${ripwireGuidance}
        <!-- RIPWIRE_END -->
        <!-- AGENT_BROWSER_START -->
        ${agentBrowserGuidance}
        <!-- AGENT_BROWSER_END -->
        ${lib.optionalString hasViewportMcp ''
          <!-- VIEWPORT_START -->
          ${viewportMcp.guidance}
          <!-- VIEWPORT_END -->
        ''}<!-- CF_START -->
        ${cfCli.guidance}
        <!-- CF_END -->
        <!-- ASSISTED_BY_START -->
        ${commitTrailer.guidance}
        <!-- ASSISTED_BY_END -->
      '';

      # Qwen Code reads ~/.qwen/QWEN.md as its user-global context file, ahead
      # of the project QWEN.md/AGENTS.md chain -- the Qwen counterpart of pi's
      # and opencode's global AGENTS.md. The shared block needs a Qwen header:
      # Qwen's MCP tools are deferred behind tool_search/tool_call rather than
      # listed at session start, so the verbatim guidance would name tools
      # absent from the tool list and route Qwen to native grep instead.
      # settings.json stays a merged live document (qwenSettings above); this
      # file is flake-managed like pi's: the /memory panel can open it, but
      # edits go through this flake, and a hand-written copy appearing first
      # fails activation loudly rather than being clobbered.
      ".qwen/QWEN.md".text = ''
        ${followThrough.guidance}

        <!-- XERJ_START -->
        ## XERJ MCP tools here

        Qwen Code defers `xerj` MCP tools (`mcp__xerj__*`) to keep the tool schema budget small; discover and load them on demand with `tool_search` (`select:mcp__xerj__xerj_search` or keyword `xerj`).

        ${xerjMcp.guidanceMcp}
        <!-- XERJ_END -->
        ${lib.optionalString hasViewportMcp ''
          <!-- VIEWPORT_START -->
          ${viewportMcp.guidance}
          <!-- VIEWPORT_END -->
        ''}
      '';

      # dsh reads exactly one user-global instruction file, `$DSH_HOME/AGENTS.md`,
      # through `@deepseek-ai/dsh-agent-instructions` (plus the per-directory
      # AGENTS.md/CLAUDE.md chain and the AGENTS.local.md/CLAUDE.local.md overlays
      # under the project root). The web profile disables the host row and makes
      # each preset opt in, which minimal-agents does below. It does
      # not look at ~/.claude/CLAUDE.md, ~/.pi/agent/AGENTS.md, or opencode's
      # copy, so the shared tooling rules need a dsh copy; the zvec-grep block is
      # the dsh-named rendering from above, and the MCP servers are ordinary
      # listed tools here rather than something behind a lazy proxy. The email
      # block makes the outbound-send rule explicit even when the MCP client's
      # server instructions fail to load.
      #
      # The tooling rules also live in the hand-written ~/.claude/CLAUDE.md. That
      # file stays hand-written because Claude Code's `/memory` can rewrite it,
      # which a read-only store symlink would break; merge this binding in if it
      # ever stops being edited there.
      ".dsh/AGENTS.md".text = ''
        ${followThrough.guidance}

        # Tooling
        * Ephemeral Nix tools: prefer `nix shell nixpkgs#<pkg>… -c <cmd>` or `nix run nixpkgs#<pkg> -- …` when
          the package is known; use `, <cmd>` only as the binary-name fallback. No install requests for
          one-offs; never `nix profile install` / `nix-env -i` — declared tools belong in the flake/module.
        * Find before running: `nix-locate -w -t x 'bin/<cmd>'` (or `, -p <cmd>`) maps a command to its package;
          `nix search nixpkgs "<term>"` queries the nixpkgs index; `, manix --source nixos-options "<term>"`
          searches offline. Prefer `nix eval --json` / `nix repl` over parsing human output.
        * Verify NixOS options, never guess: `nixos-option -F .#<host> [-r] <option.path>` evaluates this
          flake's real option tree; `nix develop` provides `nil`/`nixd` completions.
        * NixOS changes are declarative: `git add` new files first (flakes ignore untracked files); secrets go
          through SOPS, never into the store or git; verify with `nixos-rebuild build --flake .#<host>`,
          `nix build .#checks.x86_64-linux.lint`, `nix flake check` when broad, and `nix fmt`. Build and
          report; activation is the human's call — never `switch`/`boot`/`test`, and no rollback, GC, or
          imperative profile/channel writes unless the user explicitly asks.
        * Build/log forensics: `nix-tree` / `nix why-depends` / `nix path-info` for closures, or `nom` for a
          live build tree; `nvd diff` for generation changes. Filter logs >50 lines with
          `awk`/`sed`/`jq`/`rg` before reading.

        <!-- EMAIL_START -->
        ${emailMcp.policy}

        In dsh the email tools are named `mcp__${emailMcp.name}__*`. If they
        are missing, the bridge or the Wrangler login is unavailable; report
        that and do not try another send path.
        <!-- EMAIL_END -->
        <!-- XERJ_START -->
        ${xerjMcp.guidanceMcp}
        <!-- XERJ_END -->
        <!-- RIPWIRE_START -->
        ## ripwire is a CLI first here

        ripwire is on PATH inside the sandbox and dsh has a shell tool, so use
        the CLI forms below via bash; they cost no context until invoked. The
        host-side `ripwire` MCP server is deliberately not mounted in this
        tier.

        ${ripwireGuidance}
        <!-- RIPWIRE_END -->
        <!-- AGENT_BROWSER_START -->
        ${agentBrowserGuidance}
        <!-- AGENT_BROWSER_END -->
        <!-- CF_START -->
        ${cfCli.guidance}
        <!-- CF_END -->
        <!-- ASSISTED_BY_START -->
        ${commitTrailer.guidance}
        <!-- ASSISTED_BY_END -->
      '';

      # dsh's user-global patch layer. Precedence is bundle layers, then the
      # profile's own `cordis.patch.yml`, then this file, then `--patch`
      # overlays, so rows here apply to every profile: web, headless, acp, sdk,
      # and the custom dsh-tui profile.
      #
      # The XERJ server (shared memory, facts, and indexed search), the
      # Playwright MCP server, the email MCP bridge, and the Google Calendar
      # MCP server are mounted here; `ripwire` stays CLI-only in the sandbox
      # rather than mounted as a host-side MCP bridge.
      #
      # XERJ's MCP bridge runs as the host user against the local `xerj` daemon
      # (`127.0.0.1:9200`), replacing the retired `agent-memory` HTTP bridge
      # while also exposing search over indexed corpora. Note that
      # `xerj_index_budget` can stat a host path passed to it; re-review with
      # the same care as Playwright if the threat model changes.
      #
      # Playwright is the deliberate exception for browser automation: it
      # runs as the host user and therefore on the host network, so it can
      # reach public web and host-loopback URLs the container's own shell
      # cannot. Its file access defaults to the session workspace and is a
      # convenience guardrail, not a security boundary; the isolated, headless
      # profile keeps it out of the user's real browser. Re-review it with the
      # same care as any other host-side bridge if the threat model changes.
      #
      # Written as YAML text (the loader reads YAML, not JSON); the row sits
      # inside a top-level `insert` with no `id`, because a patch entry with
      # an `id` and no `insert` only overrides a row that already exists.
      ".dsh/cordis.patch.yml".text = ''
        - insert:
            - id: mcp-xerj
              name: '@deepseek-ai/dsh-mcp-client'
              config:
                serverName: ${xerjMcp.name}
                transport: stdio
                command: ${builtins.toJSON xerjMcp.launcher}
                toolCallTimeoutMs: ${toString xerjMcp.timeoutMs}
                toolLoading: on-demand
                catalogDescriptionMaxLength: 80

            - id: mcp-playwright
              name: '@deepseek-ai/dsh-mcp-client'
              config:
                serverName: ${pwServerName}
                transport: stdio
                command: ${builtins.toJSON (builtins.head pwArgv)}
                args: ${builtins.toJSON (builtins.tail pwArgv)}
                toolCallTimeoutMs: ${toString pwTimeoutMs}
                toolLoading: on-demand
                catalogDescriptionMaxLength: 80

            # email MCP, through the stdio bridge in the agentic-inbox
            # checkout. The launcher exports the `email-api-key` sops secret
            # as MCP_AUTH_TOKEN (falling back to `wrangler auth token` on
            # hosts without it), so the token never appears in this patch or
            # in the Nix store. Startup failure is non-fatal (the client's
            # default): hosts without the checkout still get a working dsh,
            # just without email tools.
            - id: mcp-email
              name: '@deepseek-ai/dsh-mcp-client'
              config:
                serverName: ${emailMcp.name}
                transport: stdio
                command: ${builtins.toJSON emailMcp.runner}
                args: ${
                  builtins.toJSON [
                    emailMcp.bridge
                    "--url"
                    emailMcp.url
                  ]
                }
                toolCallTimeoutMs: 180000
                toolLoading: on-demand
                catalogDescriptionMaxLength: 80

            # Google Calendar MCP (home/google-calendar-mcp.nix): the same
            # local stdio server the other harnesses mount, so dsh sees
            # mcp__google-calendar__*. The shared launcher adds
            # the `google-calendar-oauth` sops secret path; the OAuth tokens
            # themselves live in ~/.config/google-calendar-mcp, preserved on
            # the desktop. Hosts without tokens still start -- calendar calls
            # report the missing token file instead of failing the session.
            - id: mcp-google-calendar
              name: '@deepseek-ai/dsh-mcp-client'
              config:
                serverName: ${calendarMcp.name}
                transport: stdio
                command: ${builtins.toJSON calendarMcp.launcher}
                toolCallTimeoutMs: 180000
                toolLoading: on-demand
                catalogDescriptionMaxLength: 80
      '';

    }
    // lib.optionalAttrs isDesktop {
      # Package caches are created eagerly so a first command in the sandbox
      # cannot race directory creation.
      ".local/share/pnpm/.keep".text = "";
      ".npm/.keep".text = "";
    }
    // lib.optionalAttrs hasInteractiveDsh {
      # Both interactive dsh surfaces get the shared hand-written patch,
      # including the llm-pi-ai provider set the 0.2.x profile import cannot
      # write into a store symlink; the deck keeps dsh's own default state.
      ".dsh/profiles/dsh-tui/cordis.patch.yml".source = dshProfilePatch;
      ".dsh/profiles/web/cordis.patch.yml".source = dshProfilePatch;
    };
  };

  # Nested rather than three top-level `xdg.configFile.` keys: statix's
  # repeated-keys lint flags the flat form once the third entry lands, and all
  # three are agent config anyway.
  xdg = {
    configFile = {
      "opencode/opencode.json".text = builtins.toJSON {
        "$schema" = "https://opencode.ai/config.json";

        # opencode ships permissive: every tool runs unprompted. Kept that way on
        # purpose -- the prompts were more friction than guardrail here.
        permission = {
          edit = "allow";
          bash = "allow";
          external_directory = "allow";
          webfetch = "allow";
          task = "allow";
        };

        # Compact at 140k rather than riding the gateway's 1M window up: keeps a
        # session on the card, where it is free and fast. The OpenRouter fallback
        # is then only reached by a single turn that overshoots 145k on its own --
        # a huge paste or file read -- not by a conversation growing into it.
        compaction = {
          auto = true;
          reserved = compactionReserved;
        };

        # The binary is a store path it cannot rewrite, and sessions should not
        # leave the machine unless asked for explicitly.
        autoupdate = false;
        share = "disabled";

        # All seven MCP servers live under one `mcp` key: statix's repeated-keys
        # lint (W20) flags seven sibling `mcp.<name>` assignments, the same
        # reason `xdg.configFile` above is nested rather than flat.
        mcp = {
          # XERJ stdio MCP wrapper talking to the shared `xerj` user service
          # on loopback port 9200 (search, shared memory, second brain, and
          # Query-1 facts). Replaces both zvec-grep and agent-memory.
          ${xerjMcp.name} = {
            type = "local";
            command = [ xerjMcp.launcher ];
            enabled = true;
            timeout = xerjMcp.timeoutMs;
          };

          # Declarative equivalent of `ripwire wrap opencode`'s MCP alternative
          # (v0.6.10): stdio server, no daemon to keep up --
          # each session spawns `ripwire --mcp`, which manages its own warm
          # index cache. The CLI-first blurb in AGENTS.md below is the
          # recommended path (zero context until invoked); this is the
          # warm-index alternative. `command` is the whole argv here (opencode
          # shape, top-level `mcp`).
          ripwire = {
            type = "local";
            # Resolved from the session PATH; ripwire is in home.packages.
            command = [
              "ripwire"
              "--mcp"
            ];
            enabled = true;
          };

          # Microsoft's Playwright MCP server: headless Chromium with an
          # in-memory profile (the nixpkgs wrapper's isolated default), so a
          # session cannot read or write the user's real browser profile.
          # `command` takes the whole argv here (opencode shape, top-level
          # `mcp`); pwArgv names the store path because a desktop launch may
          # not inherit the interactive PATH.
          ${pwServerName} = {
            type = "local";
            command = pwArgv;
            enabled = true;
            timeout = pwTimeoutMs;
          };

          # The email bridge dsh mounts (home/email-mcp.nix): the
          # launcher exports the `email-api-key` sops secret as MCP_AUTH_TOKEN,
          # falling back to `wrangler auth token` where it is absent. Like the
          # dsh row, registered on every host -- without the agentic-inbox
          # checkout the server just fails to connect and the session keeps its
          # other tools. The send guardrail rides opencode/AGENTS.md below: the
          # bridge's scoped-token mode answers initialize without the Worker's
          # instructions field, so server-instruction injection never sees the
          # send rule on the sops path. `command` is the whole argv here
          # (opencode shape, top-level `mcp`).
          ${emailMcp.name} = {
            type = "local";
            command = [
              emailMcp.runner
              emailMcp.bridge
              "--url"
              emailMcp.url
            ];
            enabled = true;
            timeout = 180000;
          };

          # Google Calendar MCP (home/google-calendar-mcp.nix): the same shared
          # launcher dsh mounts, pointing the server at the
          # `google-calendar-oauth` sops secret with the manual credentials copy
          # as fallback. Hosts without tokens still start -- calendar calls
          # report the missing token file instead of failing the session. Reads
          # and writes go to Sean's own calendar at his request, so no extra
          # policy text like the email server's.
          ${calendarMcp.name} = {
            type = "local";
            command = [ calendarMcp.launcher ];
            enabled = true;
            timeout = 180000;
          };
        }
        // lib.optionalAttrs hasViewportMcp {
          # Viewport computer use (home/viewport-mcp.nix): the same stdio
          # server Qwen and pi mount. Its launcher pins the session's
          # own `viewport msg` client and grim, so opencode needs no desktop
          # PATH to reach the live session.
          ${viewportMcp.name} = {
            type = "local";
            command = viewportMcp.argv;
            enabled = true;
            timeout = viewportMcp.timeoutMs;
          };
        };

        # Models picked from the TUI's model list (`/models`) live in opencode's
        # own sqlite state, so the last selection survives sessions without
        # fighting the Nix-managed config. Listing this provider is what puts
        # `cloudflare-workers-ai` in that list -- the rest of the
        # model metadata (262k context, tool calls, vision, $0.45/$3.20 per Mtok)
        # comes from models.dev, and the endpoint is built from
        # CLOUDFLARE_ACCOUNT_ID with CLOUDFLARE_API_KEY as the token.
        provider = {
          # Local Ollama. models.dev carries `ollama-cloud`, not a discoverable
          # local `ollama`, so the endpoint and the local tag are declared here.
          # The served windows mirror the pi/dsh entries: 153600 of the 160k
          # tag's 163840 and 251904 of the 262k tag's 262144, leaving room for
          # output and the 20k compaction reserve.
          # opencode reads this config directory.
          ollama = {
            npm = "@ai-sdk/openai-compatible";
            name = "Ollama (local)";
            options = {
              baseURL = "http://127.0.0.1:11434/v1";
              apiKey = "ollama"; # Ollama ignores it; the SDK wants a value
            };
            models."orcarouter/Qwen3.8-27B-Uncensored:160k" = {
              name = "Qwen3.8 27B Uncensored (160k)";
              attachment = true;
              reasoning = true;
              tool_call = true;
              limit = {
                context = 153600;
                output = 16384;
              };
              modalities = {
                input = [
                  "text"
                  "image"
                ];
                output = [ "text" ];
              };
            };
            models."qwen3.8-cyber-iq4xs:262k" = {
              name = "Qwen3.8 27B Cyber IQ4_XS (262k)";
              attachment = true;
              reasoning = true;
              tool_call = true;
              limit = {
                context = 251904;
                output = 16384;
              };
              modalities = {
                input = [
                  "text"
                  "image"
                ];
                output = [ "text" ];
              };
            };
          };
          llama-cpp = {
            npm = "@ai-sdk/openai-compatible";
            name = "llama.cpp";
            options = {
              baseURL = llamaBaseUrl;
              apiKey = "{env:LLAMA_API_KEY}";
            };
            models = {
              "qwen4-35b-a3b-rocmfp3" = {
                name = "Qwen4 35B-A3B (ROCmFP3, 4.26bpw, 256k)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 245760;
                  output = 131072;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
              "qwen4-35b-a3b-rocmfp4-fast" = {
                name = "Qwen4 35B-A3B (ROCmFP4-FAST, 4.68bpw, 128k)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 114688;
                  output = 65536;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
              "qwen4-35b-a3b" = {
                name = "Qwen4 35B-A3B (UD-Q3_K_XL, 256k)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 245760;
                  output = 131072;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
              "qwen4-35b-a3b-abliterated" = {
                name = "Qwen4 35B-A3B Abliterated (ROCmFP4-STRIX_LEAN, 128k)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 114688;
                  output = 65536;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
              "qwen4-35b-a3b-uncensored-iq2xxs" = {
                name = "Qwen4 35B-A3B Uncensored (ROCmIQ2_XXS, 384k x2)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 376832;
                  output = 131072;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
              "qwen4-35b-a3b-gsq-rco" = {
                name = "Qwen4 35B-A3B GSQ-RCO (IQ3_XXS, 384k x2)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 376832;
                  output = 131072;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
              "qwen4-35b-a3b-gsq-rco-iq2s" = {
                name = "Qwen4 35B-A3B GSQ-RCO (IQ2_S, 256k x4)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 262144;
                  output = 131072;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
            };
          };
          exl3 = {
            npm = "@ai-sdk/openai-compatible";
            name = "ExLlamaV3 (local ROCm)";
            options = {
              baseURL = "http://127.0.0.1:3953/v1";
              apiKey = "{env:LLAMA_API_KEY}";
            };
            models = {
              "qwen4-35b-a3b-exl3-24gb" = {
                name = "Qwen4 35B-A3B EXL3-24GB (4.0bpw, 192k Q5)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 196608;
                  output = 131072;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
              "qwen4-35b-a3b-exl3-16gb" = {
                name = "Qwen4 35B-A3B EXL3-16GB (2.67bpw, 640k x4)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 655360;
                  output = 131072;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
              "cyber-frost-35b-exl3-24gb" = {
                name = "Cyber-Frost 35B EXL3-24GB (4.0bpw, 192k Q5)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 196608;
                  output = 131072;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
              "cyber-frost-35b-exl3-16gb" = {
                name = "Cyber-Frost 35B EXL3-16GB (2.67bpw, 640k x4)";
                attachment = true;
                reasoning = true;
                tool_call = true;
                limit = {
                  context = 655360;
                  output = 131072;
                };
                modalities = {
                  input = [
                    "text"
                    "image"
                  ];
                  output = [ "text" ];
                };
              };
            };
          };
          cloudflare-workers-ai.models.${cfModel} = { };

          # Gemini Platform (formerly Vertex AI). models.dev already ships the
          # google-vertex catalog, so this block adds no models; a partial
          # provider block merges with the catalog the same way the cloudflare
          # row above adds one model without restating it. Authentication is
          # GOOGLE_VERTEX_API_KEY, exported by loadKey from the
          # `gemini-platform-api-key` sops secret. loadKey also exports
          # GOOGLE_VERTEX_PROJECT and GOOGLE_VERTEX_LOCATION, which this
          # plugin uses to build the project-scoped global endpoint (the
          # key's own express region does not serve the Gemini 4 models).
          google-vertex.name = "Gemini Platform (Vertex AI)";

          # Google AI Studio (the Gemini API). models.dev's `google` provider
          # already activates from GEMINI_API_KEY / GOOGLE_GENERATIVE_AI_API_KEY,
          # both exported by loadKey from the `google-aistudio-api-key` sops
          # secret; this only relabels it so the picker distinguishes it from
          # the Gemini Platform route.
          google.name = "Google AI Studio (Gemini API)";

          # Union Alpha Free. models.dev already carries it for both OpenCode
          # provider ids; the explicit declarations pin the free metadata so a
          # stale catalog cache cannot drop the model. The Zen row below is the
          # client-gated free tier, the Go row the one the exported
          # OPENCODE_API_KEY authenticates; loadKey above explains the split.
          opencode.models.${unionAlpha.opencodeId} = unionAlphaOpencodeModel;
          "opencode-go".models.${unionAlpha.opencodeId} = unionAlphaOpencodeModel;

          # DeepSeek direct API (OpenAI-compatible endpoint).
          deepseek = {
            npm = "@ai-sdk/openai-compatible";
            name = "DeepSeek";
            options = {
              baseURL = "https://api.deepseek.com/v1";
              apiKey = "{env:DEEPSEEK_API_KEY}";
            };
            models."deepseek-v4.1-flash-expires-on-0910" = {
              name = "DeepSeek V4.1 Flash";
              reasoning = true;
              tool_call = true;
              limit = {
                context = 1000000;
                output = 384000;
              };
            };
          };

          # models.dev lists the router as non-reasoning, so opencode would send no
          # thinking parameters at all for it; `reasoning` here marks it capable and
          # `options.reasoning` sets the tier the underlying coder gets.
          #
          # Caveat: opencode has a standing report of provider model `options` being
          # dropped for OpenRouter rather than forwarded (anomalyco/opencode#27361,
          # closed unresolved). Whether 1.18.18 still drops them is unverified here,
          # and the failure is silent both ways -- no plugin means the router takes
          # the strongest, priciest coder, and no reasoning block means default
          # effort. Check one live request body before trusting either.
          openrouter.models.${codingModel} = {
            reasoning = true;
            options = {
              plugins = paretoPlugin;
              reasoning.effort = "medium";
            };
          };

          # OpenRouter's copy of the same free stealth model. Vision and tool
          # calls come from models.dev; `reasoning = false` is pinned because
          # the model's advertised parameters omit reasoning (unlike the
          # OpenCode copy above), and a truthy value would only make opencode
          # expose a thinking picker for a capability the endpoint lacks.
          openrouter.models.${unionAlpha.openrouterId} = {
            name = "Union Alpha";
            reasoning = false;
            tool_call = true;
            attachment = true;
            limit = {
              context = unionAlpha.contextWindow;
              output = unionAlpha.maxTokens;
            };
            modalities = {
              input = [
                "text"
                "image"
              ];
              output = [ "text" ];
            };
          };
        }
        // qwenProvider;
      };

      # opencode loads the config-dir AGENTS.md globally; the body is shared with
      # pi's copy below. opencode's native MCP registration names tools
      # `<server>_<tool>`, so the shared block's mcp__ names need the mapping
      # header (the 0.3.1 installer no longer emits an opencode block). The
      # email block makes the outbound-send rule explicit even when the MCP
      # client's server instructions fail to load (the bridge's scoped-token
      # mode drops them).
      "opencode/AGENTS.md".text = ''
        ${followThrough.guidance}

        <!-- EMAIL_START -->
        ${emailMcp.policy}

        In opencode the email tools are named `email-mcp_<tool>` (server name
        + `_` + tool), e.g. `email-mcp_send_email`. If they are missing, the
        bridge or the Wrangler login is unavailable; report that and do not
        try another send path.
        <!-- EMAIL_END -->
        <!-- XERJ_START -->
        ${xerjMcp.guidance}
        <!-- XERJ_END -->
        <!-- RIPWIRE_START -->
        ${ripwireGuidance}
        <!-- RIPWIRE_END -->
        <!-- AGENT_BROWSER_START -->
        ${agentBrowserGuidance}
        <!-- AGENT_BROWSER_END -->
        ${lib.optionalString hasViewportMcp ''
          <!-- VIEWPORT_START -->
          ${viewportMcp.guidance}
          <!-- VIEWPORT_END -->
        ''}<!-- CF_START -->
        ${cfCli.guidance}
        <!-- CF_END -->
        <!-- ASSISTED_BY_START -->
        ${commitTrailer.guidance}
        <!-- ASSISTED_BY_END -->

      '';

      # opencode's documented global skill root (v2). A copy here makes the setup
      # independent of its `~/.claude/skills` auto-discovery fallback.
      "opencode/skills/agent-browser/SKILL.md".text = agentBrowserSkill;

      # opencode scans both `skill/` and `skills/` under a config root and
      # follows the directory symlink.
      "opencode/skills/security-audit".source = securityAuditSkill;

      # The same server in the host-agnostic format pi-mcp-adapter reads. The
      # adapter is already installed (npm:pi-mcp-adapter in ~/.pi/agent/npm) and
      # loads this user-global file automatically as the lowest-precedence of its
      # six config layers -- no `imports` entry, and opencode keeps reading its own
      # file untouched.
      #
      # Differences from the opencode block, both from the adapter's own schema:
      #   - `command` is only the executable, argv goes to `args`. The adapter does
      #     understand opencode's array form, but only when importing a host config
      #     (/mcp setup); entries read from a standard MCP file are passed through
      #     verbatim, so an array `command` here would spawn nothing.
      #   - opencode's `timeout` is `requestTimeoutMs`. Same 600s, because a cold
      #     index build is the slow call -- at the cost of a wedged server now
      #     taking 10 minutes, rather than the SDK default, to time out on every
      #     request including the lazy connect.
      #   - `enabled = true` has no counterpart: presence enables a server, and only
      #     a literal `"disabled": true` takes it out. `/mcp disable` writes that
      #     flag to the project-local `.pi/mcp.json` and never rewrites this file --
      #     which it could not do anyway, being a read-only store symlink.
      #
      # `lifecycle` is left at the adapter's default (`lazy`): it starts
      # `zg --server --stdio` on the first call and idle-drops it after 10 minutes,
      # keeping the ~200-token proxy tool in context instead of every zvec-grep
      # schema. Tool names come out as `mcp__zvec_grep__*` (the adapter's mcp__
      # naming since 2.32), matching `zgGuidance`, so that text is worth
      # re-checking if the server name or the adapter's naming mode ever changes.
      "mcp/mcp.json".text = builtins.toJSON {
        # All five servers under one `mcpServers` key (statix W20; see the
        # opencode block above).
        mcpServers = {
          ${xerjMcp.name} = {
            command = xerjMcp.launcher;
            requestTimeoutMs = xerjMcp.timeoutMs;

            searchKeywords."*" = [
              "xerj"
              "workspace"
              "codebase"
              "code"
              "semantic"
              "hybrid"
              "index"
              "search"
              "definition"
              "memory"
              "remember"
              "recall"
              "brain"
              "knowledge"
              "graph"
              "facts"
              "decision"
            ];
          };

          # The same server in the host-agnostic format pi-mcp-adapter reads:
          # `command` is only the executable, argv goes to `args`. No timeout
          # override: ripwire parses ~1s cold and answers warm in ~0.1s, so the
          # adapter default is plenty.
          #
          # Tool names come out as `ripwire_<verb>` (server name prefix +
          # upstream verb, e.g. `ripwire_for`, `ripwire_explore`), matching what
          # pi's AGENTS.md header above promises.
          ripwire = {
            command = "ripwire";
            args = [ "--mcp" ];

            searchKeywords."*" = [
              "codebase"
              "map"
              "callgraph"
              "callers"
              "impact"
              "blast"
              "radius"
              "orient"
              "explore"
              "symbols"
            ];
          };

          # Microsoft's Playwright MCP server, reached through the same lazy
          # proxy as the others: only the `mcp` tool is in context until a
          # search names it. The browser is headless Chromium with an in-memory
          # profile (the nixpkgs wrapper's isolated default), so it cannot read
          # or write the user's real browser profile. Tool names come out as
          # `playwright_browser_*`.
          ${pwServerName} = {
            command = builtins.head pwArgv;
            args = builtins.tail pwArgv;
            requestTimeoutMs = pwTimeoutMs;

            searchKeywords."*" = [
              "browser"
              "playwright"
              "web"
              "page"
              "navigate"
              "click"
              "form"
              "screenshot"
              "scrape"
              "automation"
              "ui"
              "test"
            ];
          };
        }
        // lib.optionalAttrs hasViewportMcp {
          # Viewport computer use: reached through the same lazy proxy, so the
          # tool costs no context until a search names it. The keywords carry
          # the words a task uses when the model needs to see or drive the
          # screen; `viewport` is the server name and the upstream tool name,
          # so the address is `mcp__viewport__viewport`.
          ${viewportMcp.name} = {
            command = builtins.head viewportMcp.argv;
            args = builtins.tail viewportMcp.argv;
            requestTimeoutMs = viewportMcp.timeoutMs;
            searchKeywords."*" = [
              "viewport"
              "desktop"
              "computer use"
              "screenshot"
              "screen"
              "pointer"
              "mouse"
              "click"
              "scroll"
              "keyboard"
              "type"
              "gui"
            ];
          };
        };
      };
    };
  };

  # The shared XERJ search, memory, and Query-1 facts daemon. One process owns
  # `~/.local/share/xerj/data` on loopback port 9200 (`--insecure` is bounded
  # to `127.0.0.1`, the same single-user loopback trust boundary the retired
  # `agent-memory` service used). Runs on every host that imports this module.
  systemd.user.services = {
    xerj = {
      Unit = {
        Description = "XERJ local AI search, agent memory, and Query-1 facts daemon";
        # Survive a slow start without tripping the default restart-rate limit.
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        Environment = [
          "XERJ_DISABLE_FEEDBACK=true"
        ];
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${xerjMcp.dataDirSpec}";
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe pkgs.xerj)
          "--bind"
          "127.0.0.1"
          "--port"
          (toString xerjMcp.port)
          "--insecure"
          "--data-dir"
          xerjMcp.dataDirSpec
          "--facts-model-dir"
          "${pkgs.xerj-model-bundle}"
          "--disable-feedback"
        ];
        Restart = "always";
        RestartSec = 2;
        TimeoutStopSec = 15;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # One-shot idempotent migration from the retired `agent-memory` JSONL store
    # (`~/.local/share/agent-memory/memory.jsonl`) into XERJ's `/_memory/default`
    # namespace. Runs once per host after `xerj.service` comes up and writes a
    # sentinel under `~/.local/share/xerj/migrated-agent-memory.done`.
    xerj-migrate-memory = {
      Unit = {
        Description = "Migrate legacy agent-memory JSONL graph into XERJ";
        After = [ "xerj.service" ];
        Wants = [ "xerj.service" ];
      };
      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe xerjMcp.migrateScript;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # The retired Qwen Code Telegram channel unit went with the `qwen`
    # package: dsh-im owns the bot token and the long-poll loop now, so this
    # unit had been `lib.mkIf false` for a while and had nothing left to exec.

    # Matrix appservice webhook bridge. matrix-workers pushes room events as
    # appservice transactions to https://tg.codebam.ca (cloudflared forwards
    # to 127.0.0.1:MATRIX_BRIDGE_PORT). This replaces dsh-im's /sync Matrix
    # channel, which would have held long-poll Durable Objects open.
    matrix-bridge = lib.mkIf isDesktop {
      Unit = {
        Description = "Matrix appservice webhook bridge for DeepSeek Harness";
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        ExecStart = lib.getExe pkgs.matrix-bridge;
        Environment = [
          "MATRIX_BRIDGE_PORT=3081"
          "MATRIX_BRIDGE_HOMESERVER=https://codebam.ca"
          "MATRIX_BRIDGE_BOT_USER=@dshbot:codebam.ca"
          "MATRIX_BRIDGE_ALLOWED_USER=@codebam:codebam.ca"
          "MATRIX_BRIDGE_YQ=${lib.getExe pkgs.yq-go}"
          "MATRIX_BRIDGE_SETTINGS_FILE=${config.home.homeDirectory}/.dsh/settings.yaml"
          "MATRIX_BRIDGE_MODELS_FILE=${matrixBridgeModels}"
          "MATRIX_BRIDGE_STATE_DIR=%h/.local/share/matrix-bridge"
          "MATRIX_BRIDGE_DSH=${config.home.profileDirectory}/bin/dsh"
          "MATRIX_BRIDGE_HS_TOKEN_FILE=${osConfig.sops.secrets.matrix-bridge-hs-token.path}"
          "MATRIX_BRIDGE_BOT_TOKEN_FILE=${osConfig.sops.secrets.dsh-im-matrix-token.path}"
        ];
        Restart = "always";
        RestartSec = 2;
        TimeoutStopSec = 15;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # dsh-web is kept here rather than in home/services.nix because its
    # ExecStart has to name the wrapped package defined above; it autostarted
    # on both desktop and nixos-server via default.target + user linger,
    # fronted at https://<host>.<tailnet>.ts.net/dsh/.
    dsh-web = lib.mkIf hasDshWeb {
      Unit = {
        Description = "DeepSeek Harness web UI";
        # The service has to survive a boot where tailscaled is not ready to
        # answer `tailscale status` yet; disable the default restart-rate limit.
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        # dsh's built-in sandbox-local uses process.cwd() as the
        # workspace-write root. Desktop roots it at the flake checkout;
        # nixos-server roots it at ~/git (created by server/home.nix).
        WorkingDirectory =
          if isDesktop then "/persistent/etc/nixos" else "${config.home.homeDirectory}/git";
        # The plugin is installed by dsh's plugin manager, so Nix cannot name
        # its revision in the unit text. Restart this unit after
        # `dsh plugin --profile web add` or an upgrade so the long-lived web
        # process loads the new module.
        ExecStart = lib.getExe dshWebServe;
        Restart = "always";
        RestartSec = 2;
        TimeoutStopSec = 10;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # PI Dashboard (pkgs/pi-agent-dashboard.nix): the browser front end that
    # mirrors pi sessions. Desktop-only -- that is where interactive pi runs
    # and where the bridge extensions register from. Loopback-only: the
    # tailnet reaches it through Tailscale Serve on :8444
    # (desktop/configuration/systemd.nix), which strips nothing, so the client
    # bundle's root-absolute /api and /assets URLs keep resolving.
    #
    # The zrok tunnel is off deliberately: the tailnet is the transport here,
    # and a public share would expose a control plane that can spawn agents.
    # The dashboard writes its own config on first start
    # (~/.pi/dashboard/config.json), so port and host are passed as flags --
    # flags win over the config file, which keeps the file editable from its
    # own settings UI without fighting this unit.
    #
    # Non-loopback callers need device pairing by design
    # (`pi-dashboard pair approve` on this host); the tailnet proxy is
    # forwarded loopback, so the first tab from another machine parks a
    # pairing request rather than signing itself in.
    pi-dashboard = lib.mkIf isDesktop {
      Unit = {
        Description = "PI Dashboard web UI for pi agent sessions";
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        ExecStart = lib.concatStringsSep " " [
          # getExe' with the program named: symlinkJoin carries no meta, so
          # lib.getExe falls back to the derivation name
          # (pi-agent-dashboard-wrapped-0.12.1) and systemd exits 203 on the
          # missing path.
          (lib.getExe' piDashboard "pi-dashboard")
          "--port"
          (toString piDashboardPort)
          "--host"
          "127.0.0.1"
          "--no-tunnel"
        ];
        # Sessions the dashboard spawns run `pi` from PATH, and `pi` is the
        # wrapped build from this module: naming the home profile here is what
        # gives a spawned session the same provider keys and MCP rows as a
        # terminal one.
        Environment = [
          "PATH=${config.home.profileDirectory}/bin:/run/wrappers/bin:${
            lib.makeBinPath [
              pkgs.coreutils
              pkgs.bash
              pkgs.git
              pkgs.nodejs_26
              pkgs.ripgrep
            ]
          }"
        ];
        Restart = "always";
        RestartSec = 3;
        TimeoutStopSec = 15;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # Persistent Antigravity Remote Control: the daemon registers this machine
    # with Google's web/mobile Remote Control over an outbound connection --
    # nothing listens inbound, so the desktop's tailnet port allowlist needs no
    # entry for it (the server's firewall opens no ports either). Matches
    # `agy remote-control start` without `--session`, pinned to the active
    # store path so GC after upgrades never leaves a stale imperative unit
    # behind. Autostarts at boot on the gated hosts via default.target + user
    # linger; the sign-in credential under ~/.gemini/antigravity-cli survives
    # the desktop's root wipe (modules/system/preservation.nix). Until the
    # first interactive `agy` sign-in the daemon exits 3 ("not signed in"),
    # which RestartPreventExitStatus keeps systemd from retry-looping.
    antigravity-cli-daemon = lib.mkIf (isDesktop || isServer) {
      Unit = {
        Description = "antigravity remote-control daemon";
        After = [ "network.target" ];
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        ExecStart = "${lib.getExe pkgs.antigravity-cli} remote-control serve";
        Restart = "on-failure";
        RestartSec = "10s";
        RestartPreventExitStatus = 3;
        TimeoutStopSec = "30s";
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    };

  };
}
// lib.optionalAttrs (isDesktop || isServer) {
  services.hermes-agent.settings.providers = hermesProviders;
}
