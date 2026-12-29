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

  # dsh-im resolves channel credentials through DSH's credential service,
  # which falls back to environment variables named after each ref. Export the
  # Telegram ref here so the bridge never needs the token in its config file.
  # The Matrix channel moved to the appservice webhook bridge; only dsh-web
  # sources this loader.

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
        "deepseek-v4.1-flash-1214" = {
          name = "DeepSeek V4.1 Flash 1214";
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

  # NanoGPT's OpenAI-compatible gateway (https://api.nano-gpt.com/api/v1). This is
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
      id = "deepseek/deepseek-v4-flash-latest";
      name = "DeepSeek Flash Latest";
      context = 1048576;
      output = 393216;
      vision = true;
      tool_call = true;
      efforts = [
        "none"
        "low"
        "high"
        "max"
      ];
      cost = {
        input = 0.15;
        output = 0.6;
        cacheRead = 0.003;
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

  # The appservice bridge lists models from two sources: this JSON (the full
  # opencode-go catalog) and the provider routes in ~/.dsh/settings.yaml via
  # yq, so !models reflects the same set the web profile can actually use.

  # Per-wire base URLs; see opencodeGoModels above for the /v1 conventions.

  # Only the catalog, the default selection, the MCP fleet and the Telegram
  # channel are managed: `/model`, `/auth` and the theme picker write the
  # same file, so the merge keeps every other key the TUI has stored. jq's
  # `*` replaces arrays wholesale, so shrinking a protocol's list drops the
  # retired routes from the live document rather than leaving them past the
  # managed list's end; a dropped protocol KEY would linger instead, because
  # the merge is per-key over modelProviders' three protocol objects.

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

  # Headroom opencode keeps before it auto-compacts; see `compaction` below.

  # The desktop client of the v2 line: upstream's 2.0.x AppImage, and
  # the build that hosts the integrated browser the agent's browser.* tools
  # attach to. The historical `-beta` name stays so the command, desktop-entry
  # id, and icon names don't change. Wrapped with loadKey because a .desktop
  # launch inherits no shell environment, and it needs the same provider secrets
  # as the CLI.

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

  # pi-coding-agent and pi-agent-dashboard were removed from the harness set at the user's request.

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

  # The web profile's persistent front door. dsh refuses --host 0.0.0.0, so
  # the server itself stays on loopback; Tailscale Serve on :443 (directly on
  # nixos-server, via nginx on nixos-desktop) owns the tailnet-facing TLS
  # endpoint under /dsh/.

  # dsh-web runs persistently on both desktop and nixos-server (autostarted on
  # boot via default.target + user linger), exposed at
  # https://<host>.<tailnet>.ts.net/dsh/.
  isDesktop = osConfig.networking.hostName == "nixos-desktop";
  isServer = builtins.elem osConfig.networking.hostName [
    "nixos-server"
    "nixos-server-ephemeral"
  ];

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

  # dsh-web-app's bundle inserts `subagent-model-selection-settings`, and an
  # id-targeted patch row with no `insert` overrides that EXISTING row's
  # config. The scoped `dsh-tui-subagent-model-selection-settings` id the
  # old dsh-tui bundle carried is gone with that bundle (current dsh ships no
  # TUI app), so the second row it needed was dropped.

  # dsh 0.2.x keeps plugin config in the active profile's patch: the legacy
  # harness-home settings.yaml is imported once into whichever profile boots
  # first, and that import cannot persist into a read-only store symlink
  # (patch targets must be writable). The interactive profiles therefore get
  # the llm-pi-ai provider set in the patch itself, rendered from the same
  # dshSettings document so the two cannot drift; profiles with writable
  # patches keep receiving it through settings.yaml's one-shot import.

  # Desktop-only dsh command: source the model API keys outside the harness
  # (loadDshKey -- both OpenCode Go subscriptions resolve; a one-off
  # `DSH_OPENCODE_SUB=2 dsh` runs this session against the second), then run
  # the upstream binary. Starting in $HOME is refused: dsh's built-in sandbox
  # roots its writable workspace at the process cwd, so $HOME would hand the
  # agent the whole home directory.

  # Tailscale Serve forwards the browser's original Host header, so dsh's
  # browser-trust fence has to trust the MagicDNS authority. Resolve it at
  # start instead of embedding <host>.<tailnet>.ts.net in this repo; Serve
  # terminates TLS on 443 and strips /dsh/, so the bare MagicDNS hostname is
  # the exact authority the browser sends.

  # Flip which OpenCode Go subscription the dsh launchers resolve
  # OPENCODE_API_KEY to. Writes the choice file read by loadDshKey and
  # restarts the web UI so it picks the change up; running terminal sessions
  # keep their old key, so start a new one (or run `DSH_OPENCODE_SUB=2 dsh`
  # for a one-off). Only dsh consults this; the other agents keep their own
  # key wiring.

  # dsh only prints its loopback URL; the browser's first visit has to carry
  # the per-process launch token to the Serve authority. The signed session
  # cookie it mints persists across dsh restarts (the signing secret lives in
  # ~/.dsh/.credentials.yaml), so this is a recovery path, not a daily command.
  #
  # The URL line is emitted by the dsh process itself; select the current
  # systemd invocation instead of filtering on MainPID so the token still
  # resolves across restarts and wrapper changes.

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
    providers = {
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
          {
            _launch = true;
            contextWindow = 131072; # 144k ctx less 16k output headroom
            id = "nanbeige4.3-3b-dflash2";
            input = [ "text" ];
            maxTokens = 65536;
            name = "Nanbeige4.3 3B (Q8_0 + DFlash2, 144k)";
            reasoning = true;
            thinkingLevelMap = {
              off = "none";
              minimal = "high";
              low = "high";
              medium = "high";
              high = "high";
              xhigh = "high";
              max = "high";
            };
          }
          {
            _launch = true;
            contextWindow = 278528; # 288k ctx less 16k output headroom
            id = "muse-glimmer-1.5-30b";
            input = [ "text" ];
            maxTokens = 65536;
            name = "Muse Glimmer 1.5 30B (INT4 Q4_K + DFlash, 288k)";
            reasoning = true;
            thinkingLevelMap = {
              off = "low";
              minimal = "low";
              low = "low";
              medium = "medium";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
          }
        ];
      };

      # NanoGPT (OpenAI-compatible gateway). Like llama.cpp this is a provider
      # pi does not ship, so endpoint, protocol, auth, and the curated
      # catalog live here; model metadata is projected from nanogptModels
      # above.
      "nano-gpt" = {
        api = "openai-completions";
        apiKey = "$NANOGPT_API_KEY";
        baseUrl = "https://api.nano-gpt.com/api/v1";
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
        {
          id = "deepseek-v4.1-flash-1214";
          name = "DeepSeek V4.1 Flash 1214";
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

  # XERJ (home/xerj.nix holds the definition): `nixos-server` is the single
  # canonical hub with the only local daemon (loopback port 9200) and notes
  # autoindexer; `nixos-desktop` runs no local writer and reaches the hub via
  # the `xerj-tunnel.service` SSH local forward to 127.0.0.1:9210. Other hosts
  # keep their local-only daemon on 9200. Shared stdio MCP wrapper, memory
  # migration script, and standing guidance. Replaces both zvec-grep and
  # agent-memory.
  xerjMcp = import ./xerj.nix { inherit lib pkgs osConfig; };

  # Desktop-only XERJ autoindex watchers for the 17 main working repositories.
  # Each prefix was seeded once against the canonical hub before these units
  # existed; a watcher only refreshes its existing prefix and owns the shared
  # per-prefix state dir under ~/.local/share/xerj/autoindex/<prefix>. The CLI
  # ignores XERJ_URL, so `--url` is passed explicitly, and `--watch` keeps the
  # index current over the xerj-tunnel forward. ConditionPathExists makes a
  # missing checkout a clean no-op instead of a crash-loop. Upstream clones
  # (nixpkgs, llama.cpp, obs-studio, ...) are deliberately absent.
  xerjAutoindexRepos = {
    nixos = "/persistent/etc/nixos";
    viewport = "${config.home.homeDirectory}/Documents/git/Viewport";
    viewport-vulkan = "${config.home.homeDirectory}/Documents/git/viewport-vulkan";
    sops-pass = "${config.home.homeDirectory}/Documents/git/sops-pass";
    sops-pass-mobile = "${config.home.homeDirectory}/Documents/git/sops-pass-mobile";
    ember-stt = "${config.home.homeDirectory}/Documents/git/ember-stt";
    hermes-ember-stt = "${config.home.homeDirectory}/Documents/git/hermes-ember-stt";
    hermes-skills = "${config.home.homeDirectory}/Documents/git/hermes-skills";
    mailflare = "${config.home.homeDirectory}/Documents/git/mailflare";
    agentic-inbox = "${config.home.homeDirectory}/Documents/git/agentic-inbox";
    agentic-inbox-mobile = "${config.home.homeDirectory}/Documents/git/agentic-inbox-codebam-mobile";
    matrix-workers = "${config.home.homeDirectory}/Documents/git/matrix-workers";
    cf-workers-telegram-bot = "${config.home.homeDirectory}/Documents/git/cf-workers-telegram-bot";
    seanbehan-ca = "${config.home.homeDirectory}/Documents/git/seanbehan.ca";
    sigma-bugbounty-mono = "${config.home.homeDirectory}/Documents/sigma-bugbounty-mono";
    codedash = "${config.home.homeDirectory}/Documents/git/codedash";
    nyx = "${config.home.homeDirectory}/Documents/git/nyx";
  };

  xerjAutoindexUnits = lib.mapAttrs' (
    prefix: repoPath:
    lib.nameValuePair "xerj-autoindex-${prefix}" {
      Unit = {
        Description = "XERJ autoindex watcher for ${prefix}";
        After = [ "xerj-tunnel.service" ];
        Wants = [ "xerj-tunnel.service" ];
        ConditionPathExists = [ repoPath ];
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${config.home.homeDirectory}/.local/share/xerj/autoindex/${prefix}";
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe pkgs.xerj)
          "autoindex"
          repoPath
          "--url"
          xerjMcp.url
          "--prefix"
          prefix
          "--plan"
          "code-and-docs"
          "--watch"
          "--no-graph"
          "--yes"
          "--disable-feedback"
          "--state-dir"
          "${config.home.homeDirectory}/.local/share/xerj/autoindex/${prefix}"
        ];
        Restart = "always";
        RestartSec = 5;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    }
  ) xerjAutoindexRepos;

  # Obsidian vault MCP (home/obsidian-mcp.nix): filesystem-native server over
  # ~/Documents/notes (vault id `notes`), mounted only where the vault exists
  # (nixos-desktop via Antigravity CLI `agyMcpConfig`; the default Hermes
  # profile on desktop and the archiver profile in home/hermes.nix also mount it).
  obsidianMcp = import ./obsidian-mcp.nix { inherit config pkgs; };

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

  # The Assisted-by commit trailer rule (home/commit-trailer.nix): defined once
  # and interpolated into the dsh, pi and opencode global AGENTS.md below.
  commitTrailer = import ./commit-trailer.nix;

  # The follow-through rule (home/follow-through.nix): one text shared by the
  # dsh, pi, opencode and qwen global instruction files, so the default --
  # verify, commit atomically, push, deploy after CI -- cannot drift per harness.
  followThrough = import ./follow-through.nix;
  buildGuidance = import ./build-guidance.nix;

  # ripwire's use-when blurb, copied verbatim from the packaged binary's own
  # `ripwire wrap opencode` output (v0.6.10): the CLI-first protocol both
  # harnesses share, since both have a shell tool. Re-derive it the same way
  # (`ripwire wrap opencode`) when bumping ripwire. The RIPWIRE_START/END
  # markers stay per-host, mirroring the ZVEC_GREP block.

  # The upstream package embeds a thin discovery stub at
  # `$out/skills/agent-browser/SKILL.md`; each harness's skill loader only needs
  # a copy under its own root. The one line that does not hold on NixOS is the
  # install command -- there is nothing to install: the CLI is already on PATH
  # via home.packages and Chrome/Chromium comes from home/programs.nix.
  # Replacing that line keeps the package's own name, description, and trigger
  # list version-matched, instead of carrying a parallel hand-written stub that
  # would drift when agent-browser is bumped.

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

  # Copy the bundle out of the fetched tree instead of linking
  # ${securityAuditSrc}/skills/security-audit directly: upstream's MIT
  # LICENSE sits at the repo root, outside the skill directory, and the
  # installed copy should carry the notice with it.

  # Always-loaded companion to that stub. The skill body is only fetched when
  # the agent loads the skill, so the no-install rule and the snapshot-refresh
  # loop belong in every harness's global instruction file too. The text is the
  # same for dsh, opencode, and pi: agent-browser is a CLI and all three have a
  # shell tool, so there is no harness-specific naming or proxy layer to explain.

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

  # settings.yaml is dsh's live user-overrides document: the Models page and the
  # onboarding/permission toggles write it, and dsh hot-reloads external edits.
  # So it cannot be a read-only store symlink any more than pi's settings.json
  # can; merge the managed namespace into it instead, preserving every key dsh
  # wrote. An unparseable document (a half-finished hand edit) is backed up
  # rather than silently overwritten, then rebuilt from the managed keys.

  # dsh-tui's first-run wizard is gated by ~/.dsh-tui/onboarding.json, a pref
  # file the TUI writes when the wizard is finished (it is deliberately not a
  # cordis config row). These hosts have already been through the guide, so pin
  # the completed record on activation: a freshly copied profile must not replay
  # it. Keep it a real file rather than a store symlink so a future wizard
  # revision can still stamp a newer version, and leave an existing newer
  # completion alone.

  # opencode's v2 CLI settings document (`cli.json`) is written by the TUI itself
  # -- Ctrl+P "Open settings", and the thinking toggle migrated out of v1's
  # state -- so it cannot become a read-only store symlink the way opencode.json
  # still is. Merge the managed keys in, Nix winning, the same treatment pi's
  # settings.json gets. Only the thinking default is managed: `session.thinking
  # = "hide"` is the config-level form of the v1 `/thinking` toggle, so reasoning
  # blocks stay out of the transcript while every other key the TUI writes
  # (theme, tabs, ...) survives an activation.

  # ~/.qwen/settings.json is the same kind of live document (/auth, /model and
  # the theme picker write it), so the managed catalog and MCP fleet are
  # merged in, Nix keys winning, rather than symlinked. `mcpServers` merges
  # per server, so a server the user added with `qwen mcp add` survives;
  # each `modelProviders.<protocol>` list is an array and jq's `*` replaces
  # arrays wholesale, which is what retires the old catalog entries.

  # Seed unit for `~/.config/systemd/user/antigravity-cli-daemon.service`:
  # matches `agy remote-control start` (without `--session`), pointing at the
  # self-updatable `~/.local/bin/agy` binary. Installed as a regular writable
  # file when absent so `agy remote-control start/stop` and remote updates can
  # modify or replace it without hitting EROFS on a Nix-store symlink; Nix
  # overrides live in the `90-nix.conf` drop-in below.
  agyDaemonUnitTemplate = pkgs.writeText "antigravity-cli-daemon.service" ''
    [Unit]
    Description=antigravity remote-control daemon
    After=network.target

    [Service]
    Type=simple
    ExecStart=${config.home.homeDirectory}/.local/bin/agy remote-control serve
    Restart=on-failure
    RestartSec=10s
    RestartPreventExitStatus=3
    TimeoutStopSec=30s
    StandardOutput=journal
    StandardError=journal

    [Install]
    WantedBy=default.target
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
      }
      // lib.optionalAttrs isDesktop {
        # Obsidian vault (home/obsidian-mcp.nix): desktop-only; filesystem
        # native, so no running Obsidian app is required. Timeouts are in
        # seconds in agy's config shape.
        ${obsidianMcp.name} = {
          command = builtins.head obsidianMcp.argv;
          args = builtins.tail obsidianMcp.argv;
          timeoutSeconds = 60;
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

    # Direct DeepSeek API (pre-funded balance + deepseek-search-fetch).
    # `deepseek-flash` serves DeepSeek-V4.1-Flash-1214 with 50% off-peak pricing
    # outside Mon-Fri 01:00-04:00 & 06:00-10:00 UTC.
    deepseek = {
      name = "DeepSeek";
      api = "https://api.deepseek.com/v1";
      key_env = "DEEPSEEK_API_KEY";
      transport = "chat_completions";
      discover_models = true;
    };

    nano-gpt = {
      name = "NanoGPT";
      api = "https://api.nano-gpt.com/api/v1";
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

    openrouter = {
      name = "OpenRouter";
      api = "https://openrouter.ai/api/v1";
      key_env = "OPENROUTER_API_KEY";
      transport = "chat_completions";
      discover_models = true;
      # Route OpenRouter traffic to Google (Vertex) first for Gemini/Muse and
      # DeepSeek second for DeepSeek models; allow_fallbacks lets OpenRouter
      # fall through to other providers instead of hard-429ing when saturated.
      extra_body.provider = {
        order = [
          "Google"
          "DeepSeek"
        ];
        allow_fallbacks = true;
      };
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
  };
in
{
  home = {
    activation = {
      # Seed `~/.local/bin/agy` on first activation if missing so fresh hosts
      # work immediately (even offline), without overwriting updates from
      # `agy update` or Remote Control.
      agySeedBinary = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        agy_bin="$HOME/.local/bin/agy"
        if [ ! -e "$agy_bin" ] && [ ! -L "$agy_bin" ]; then
          run ${pkgs.coreutils}/bin/install -Dm755 ${lib.getExe pkgs.antigravity-cli} "$agy_bin"
        fi
      '';

      # Ensure `~/.config/systemd/user/antigravity-cli-daemon.service` is a
      # regular writable unit so `agy remote-control start/stop` and remote
      # updates work in place without EROFS.
      agyDaemonUnit = lib.mkIf (isDesktop || isServer) (
        lib.hm.dag.entryAfter [ "linkGeneration" "agySeedBinary" ] ''
          unit="$HOME/.config/systemd/user/antigravity-cli-daemon.service"
          wants="$HOME/.config/systemd/user/default.target.wants/antigravity-cli-daemon.service"
          run ${pkgs.coreutils}/bin/mkdir -p "$(dirname "$unit")" "$(dirname "$wants")"
          if [ -L "$unit" ]; then
            run ${pkgs.coreutils}/bin/rm -f "$unit"
          fi
          if [ ! -e "$unit" ]; then
            run ${pkgs.coreutils}/bin/install -m 0644 ${agyDaemonUnitTemplate} "$unit"
          fi
          if [ ! -e "$wants" ] && [ ! -L "$wants" ]; then
            run ${pkgs.coreutils}/bin/ln -s ../antigravity-cli-daemon.service "$wants"
          fi
          ${pkgs.systemd}/bin/systemctl --user daemon-reload 2>/dev/null || true
        ''
      );

      # Patch Hermes's `gemini-postpaid` provider URL with the sops-managed
      # Gemini Platform project ID after hermesAgentSetup (and the assistant
      # profile sync, which also declares gemini-postpaid) writes config.yaml.
      hermesGeminiPostpaid = lib.mkIf (isDesktop || isServer) (
        lib.hm.dag.entryAfter
          [
            "writeBoundary"
            "hermesAgentSetup"
            "hermesProfile-assistant"
          ]
          ''
            vp_project=/run/secrets/gemini-platform-project
            for cfg in "$HOME/.hermes/config.yaml" "$HOME/.hermes/profiles/assistant/config.yaml"; do
              if [ -f "$cfg" ] && run ${pkgs.yq-go}/bin/yq -e '.providers | has("gemini-postpaid")' "$cfg" >/dev/null 2>&1; then
                if [ -r "$vp_project" ]; then
                  vp_base="https://aiplatform.googleapis.com/v1beta1/projects/$(cat "$vp_project")/locations/${geminiPlatformLocation}/endpoints/openapi"
                  VP_BASE="$vp_base" run ${pkgs.yq-go}/bin/yq -i '.providers."gemini-postpaid".api = strenv(VP_BASE)' "$cfg"
                else
                  run ${pkgs.yq-go}/bin/yq -i 'del(.providers."gemini-postpaid")' "$cfg"
                fi
              fi
            done
          ''
      );
    };

    file = {
      # Antigravity CLI (`agy`) MCP fleet and global rules plugin.
      ".gemini/config/mcp_config.json".source = agyMcpConfig;
      ".gemini/config/plugins/psychoscript".source = pkgs.fetchFromGitHub {
        owner = "codebam";
        repo = "antigravity-psychoscript";
        rev = "3227f25a83033d02eb82d8e7c9e50f70bec9bc1f";
        hash = "sha256-5rakDlZ6rwWmcVbP+S4cxlYLbEEh1c4BiLqnPSOmeNg=";
      };
      ".gemini/config/plugins/nixos-rules/plugin.json".text = builtins.toJSON {
        name = "nixos-rules";
        version = "0.1.0";
        description = "Declarative global agent rules managed by the NixOS flake.";
      };
      ".gemini/config/plugins/nixos-rules/rules/AGENTS.md".text = ''
        ${followThrough.guidance}

        ${commitTrailer.guidance}
        ${lib.optionalString isDesktop buildGuidance.guidance}
      '';
    };
  };

  xdg.configFile."systemd/user/antigravity-cli-daemon.service.d/90-nix.conf" =
    lib.mkIf (isDesktop || isServer)
      {
        text = ''
          [Unit]
          StartLimitIntervalSec=0

          [Service]
          Environment=PATH=${config.home.homeDirectory}/.local/bin:${config.home.profileDirectory}/bin:/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin
        '';
      };

  # Shared XERJ search, memory, and Query-1 facts daemon (127.0.0.1:9200).
  # `nixos-desktop` has no local writer: it talks to the `nixos-server` hub
  # through `xerj-tunnel` on 127.0.0.1:9210 instead.
  systemd.user.services = {
    xerj = lib.mkIf (!isDesktop) {
      Unit = {
        Description = "XERJ local AI search, agent memory, and Query-1 facts daemon";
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

    xerj-migrate-memory = lib.mkIf (!isDesktop) {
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

    # Desktop only: loopback SSH forward to the canonical hub. BatchMode keeps
    # the unit non-interactive; ExitOnForwardFailure makes a port collision
    # fail the unit so Restart retries instead of running degraded;
    # ServerAlive* reaps a dead tailnet connection so Restart reconnects. The
    # short hostname `nixos-server` is the name that resolves and verifies
    # non-interactively on desktop; do not substitute the MagicDNS FQDN.
    xerj-tunnel = lib.mkIf isDesktop {
      Unit = {
        Description = "SSH local forward to the canonical XERJ hub on nixos-server";
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        ExecStart = lib.concatStringsSep " " [
          "${pkgs.openssh}/bin/ssh"
          "-N"
          "-o"
          "BatchMode=yes"
          "-o"
          "ExitOnForwardFailure=yes"
          "-o"
          "ServerAliveInterval=15"
          "-o"
          "ServerAliveCountMax=3"
          "-L"
          "127.0.0.1:${toString xerjMcp.tunnelPort}:127.0.0.1:${toString xerjMcp.port}"
          xerjMcp.hubHost
        ];
        Restart = "always";
        RestartSec = 5;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # Canonical hub only: the persistent nixos-server mirrors ~/Documents/notes
    # through obsidian-vault-sync.service, so its XERJ daemon owns the notes
    # index. Desktop reaches that index over the tunnel. Excluded from
    # nixos-server-ephemeral, which does not run the vault sync.
    xerj-autoindex-notes = lib.mkIf (osConfig.networking.hostName == "nixos-server") {
      Unit = {
        Description = "XERJ autoindex watcher for the Obsidian vault";
        After = [ "xerj.service" ];
        Wants = [ "xerj.service" ];
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${config.home.homeDirectory}/Documents/notes ${config.home.homeDirectory}/.local/share/xerj/autoindex/notes";
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe pkgs.xerj)
          "autoindex"
          "${config.home.homeDirectory}/Documents/notes"
          "--prefix"
          "notes"
          "--watch"
          "--no-graph"
          "--state-dir"
          "${config.home.homeDirectory}/.local/share/xerj/autoindex/notes"
        ];
        Restart = "always";
        RestartSec = 5;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    };
  }
  // lib.optionalAttrs isDesktop xerjAutoindexUnits;
}
// lib.optionalAttrs (isDesktop || isServer) {
  services.hermes.settings.providers = hermesProviders;
}
