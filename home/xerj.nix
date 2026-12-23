# Shared values for XERJ: local AI-native search engine, shared agent memory
# (`/_memory/{ns}`), second-brain graph (`/_graph`), and Query-1 neurosymbolic
# facts engine (`/_facts`).
#
# `nixos-server` is the single canonical hub: its `xerj` systemd user service
# owns the data directory on loopback port 9200. `nixos-desktop` runs no local
# writer; it reaches the hub through an SSH local forward (`xerj-tunnel.service`
# in home/agents.nix) on loopback port 9210, so its `XERJ_URL`, CLI `--url`, and
# MCP launcher all target the hub's `/_memory/default` and `/_facts`. Every
# host connects via the `xerj mcp` stdio wrapper below; hosts other than
# `nixos-desktop`/`nixos-server` keep their original local-only daemon on 9200.
#
# Replaces both `zvec-grep` (workspace hybrid search) and `agent-memory`
# (`mcp-server-memory` behind `mcp-proxy`). Imported by `home/agents.nix` and
# `home/hermes.nix` so the daemon unit, migration unit, per-harness MCP
# registrations, and standing guidance cannot drift.
{
  lib,
  pkgs,
  osConfig,
}:
let
  hostName = osConfig.networking.hostName;
  hubHost = "nixos-server";
  isHub = hostName == hubHost;
  useTunnel = hostName == "nixos-desktop";
  name = "xerj";
  # `port` is the hub/local daemon's own listen port; `url` is where this
  # host's clients connect.
  port = 9200;
  tunnelPort = 9210;
  hubUrl = "http://127.0.0.1:${toString port}";
  url = if useTunnel then "http://127.0.0.1:${toString tunnelPort}" else hubUrl;
  dataDirSpec = "%h/.local/share/xerj/data";
  timeoutMs = 120000;

  # Stdio MCP launcher shared by every harness. Baking the store path and flags
  # into one wrapper keeps desktop launches (minimal PATH) working, prevents
  # `xerj mcp` from spawning a second unmanaged daemon (`--no-autostart`),
  # disables unsolicited telemetry/PRs (`--disable-feedback`), and ensures
  # `xerj_facts_ask` is always listed even if a client connects while Query-1
  # is still preloading (`XERJ_MCP_FACTS=on`).
  launcher = pkgs.writeShellScript "xerj-mcp" ''
    export XERJ_URL=${lib.escapeShellArg url}
    export XERJ_NO_AUTOSTART=1
    export XERJ_DISABLE_FEEDBACK=true
    export XERJ_MCP_FACTS=on
    exec ${lib.getExe pkgs.xerj} mcp \
      --url ${lib.escapeShellArg url} \
      --no-autostart \
      --disable-feedback \
      "$@"
  '';

  # One-shot idempotent migration from the retired `agent-memory` JSONL graph
  # (`~/.local/share/agent-memory/memory.jsonl`) into XERJ's `/_memory/default`
  # namespace. Uses deterministic content-hashed IDs so an interrupted run can
  # safely resume, and writes a sentinel once complete.
  migrateScript = pkgs.writeShellApplication {
    name = "xerj-migrate-agent-memory";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      src="$HOME/.local/share/agent-memory/memory.jsonl"
      state_dir="$HOME/.local/share/xerj"
      sentinel="$state_dir/migrated-agent-memory.done"

      if [ -f "$sentinel" ] || [ ! -s "$src" ]; then
        exit 0
      fi

      ready=0
      for _ in $(seq 1 60); do
        if curl -fsS "${url}/" >/dev/null 2>&1; then
          ready=1
          break
        fi
        sleep 1
      done
      if [ "$ready" -ne 1 ]; then
        echo "xerj daemon at ${url} did not become ready in time" >&2
        exit 1
      fi

      jq -c '
        if .type == "entity" then
          . as $e | (.observations // [])[] | {
            kind: "entity",
            text: "\($e.name) (\($e.entityType // "entity")): \(.)",
            metadata: {
              source: "agent-memory-migration",
              entity: $e.name,
              entityType: ($e.entityType // "entity")
            }
          }
        elif .type == "relation" then
          {
            kind: "relation",
            text: "\(.from) --[\(.relationType)]--> \(.to)",
            metadata: {
              source: "agent-memory-migration",
              from: .from,
              to: .to,
              relationType: .relationType
            }
          }
        else
          empty
        end
      ' "$src" | while IFS= read -r entry; do
        id="migrated-$(printf '%s' "$entry" | sha256sum | cut -c1-24)"
        payload=$(jq -c --arg id "$id" '{ id: $id, text: .text, metadata: .metadata }' <<<"$entry")
        curl -fsS -X POST "${url}/_memory/default" \
          -H 'content-type: application/json' \
          -d "$payload" >/dev/null
      done

      mkdir -p "$state_dir"
      touch "$sentinel"
    '';
  };

  # Describes the deployment shape in standing guidance; the hub is
  # authoritative for `/_memory/default` and `/_facts` across the fleet.
  deploymentGuidanceBase =
    if useTunnel then
      ''
        XERJ is not run locally on this host. The single canonical XERJ hub runs
        on `${hubHost}` at `${hubUrl}` (loopback only); this machine reaches it
        through a local SSH forward at `${url}` (`xerj-tunnel.service`), and the
        `xerj` MCP server (plus the `xerj` CLI on PATH) is shared by every
        harness on this machine.
      ''
    else if isHub then
      ''
        A local `xerj` daemon runs on `${url}` with XERJ Query-1 enabled, and the
        `xerj` MCP server (plus the `xerj` CLI on PATH) is shared by every
        harness on this machine. This host is the canonical XERJ hub: desktop
        harnesses reach this daemon through a loopback SSH tunnel.
      ''
    else
      ''
        A local `xerj` daemon runs on `${url}` with XERJ Query-1 enabled, and the
        `xerj` MCP server (plus the `xerj` CLI on PATH) is shared by every
        harness on this machine.
      '';

  deploymentGuidance =
    if useTunnel then
      deploymentGuidanceBase + " Memory and facts live on the hub and are shared fleet-wide.\n"
    else if isHub then
      deploymentGuidanceBase + " `/_memory/default` and `/_facts` are shared fleet-wide.\n"
    else
      deploymentGuidanceBase;

  memorySharingGuidance =
    if useTunnel then
      "XERJ's `default` memory namespace is *the* shared durable memory across every harness on this machine and on the `${hubHost}` hub (writes go through the tunnel to the hub), so a fact worth keeping belongs here rather than in a harness-local file."
    else if isHub then
      "XERJ's `default` memory namespace on this hub is *the* shared durable memory across every harness on the fleet — harnesses on `${hubHost}` and desktop harnesses over the tunnel — so a fact worth keeping belongs here rather than in a harness-local file."
    else
      "On this machine XERJ's `default` memory namespace is *the* shared durable memory across every harness, so a fact worth keeping belongs here rather than in a harness-local file.";

  searchSection = ''
    ### Workspace search and reference coding
    - Use native Grep / `rg` when an exact literal, regex, path, or exhaustive occurrence list is sufficient.
    - Use `${name}_xerj_search` (plain string `query` ranks definitions first), `${name}_xerj_def` (symbol definitions), `${name}_xerj_semantic_search` / `${name}_xerj_hybrid_search`, `${name}_xerj_batch_search`, and `${name}_xerj_map` for conceptual/hybrid search, cross-file discovery, or exploring autoindexed corpora.
    - To index a project folder for search, run `xerj autoindex <folder> --prefix <name>` via shell (keep `--prefix` distinct per project). Check `${name}_xerj_status` if unsure what is indexed.
    - Never delete an index you did not create in the current session.
  '';

  # Rendered into each harness's standing instructions. opencode names MCP
  # tools `<server>_<tool>`; dsh and Qwen Code name them `mcp__<server>__<tool>`.
  guidance = ''
    ## XERJ (search, shared agent memory, and facts)

    ${deploymentGuidance}

    ${searchSection}

    ### Shared agent memory (`/_memory/default`)
    - `${name}_xerj_memory_recall { namespace: "default", query, hybrid: true }` — recall durable facts, preferences, decisions, and conventions.
    - `${name}_xerj_memory_store { namespace: "default", text, metadata? }` — store durable, user-relevant facts (not transient chatter). Recall before writing to avoid duplicates.
    - `${name}_xerj_brain_overview` / `${name}_xerj_brain_ego` / `${name}_xerj_brain_link` / `${name}_xerj_brain_unlink` — evidence-backed links between indexed documents.
    - `${name}_xerj_facts_ask { namespace, question }` — query structured facts stored under `/_facts/<namespace>` via XERJ Query-1.
    - ${memorySharingGuidance}

    ### Memory layers (split by audience)
    - **Canonical / human-facing memory — Obsidian vault (`~/Documents/notes`, XERJ prefix `notes`)**: autoindexed and watched into XERJ. Holds architecture docs, project specs, runbooks, decisions, and curated summaries as Markdown. Query it with `${name}_xerj_search` using `prefix: "notes"`, or `${name}_xerj_hybrid_search` using `index: "notes-*"` (CLI: `xerj search --prefix notes "<query>"`) for semantic/hybrid hits and exact `path:line` passages without loading whole files.
    - **Working / agent-facing memory — XERJ `/_memory/{namespace}` and `/_facts/{namespace}`**: `${name}_xerj_memory_store` / `${name}_xerj_memory_recall` for high-frequency episodic learnings and per-agent/per-task notes (shared namespace `default`); `${name}_xerj_facts_ask` for structured facts. Agents read/write it automatically; humans rarely hand-edit it.
    - Rule of thumb: if a human would want to read or edit it, write a Markdown note in the vault; if an agent recalls or overwrites it mechanically, use XERJ memory/facts. Do not duplicate content across layers.
  '';
  # Hermes memory is handled by its memory-provider plugin (hermes-memory-xerj),
  # so Hermes standing guidance advertises XERJ search only and never tells the
  # agent to call XERJ memory tools directly.
  guidanceSearchOnly = ''
    ## XERJ (search)

    ${deploymentGuidanceBase}

    ${searchSection}
  '';

  # The `mcp__<server>__<tool>` rendering (dsh, Qwen Code, pi-mcp-adapter).
  renderMcp =
    builtins.replaceStrings
      [
        "${name}_xerj_search"
        "${name}_xerj_def"
        "${name}_xerj_semantic_search"
        "${name}_xerj_hybrid_search"
        "${name}_xerj_batch_search"
        "${name}_xerj_map"
        "${name}_xerj_status"
        "${name}_xerj_memory_recall"
        "${name}_xerj_memory_store"
        "${name}_xerj_brain_overview"
        "${name}_xerj_brain_ego"
        "${name}_xerj_brain_link"
        "${name}_xerj_brain_unlink"
        "${name}_xerj_facts_ask"
      ]
      [
        "mcp__${name}__xerj_search"
        "mcp__${name}__xerj_def"
        "mcp__${name}__xerj_semantic_search"
        "mcp__${name}__xerj_hybrid_search"
        "mcp__${name}__xerj_batch_search"
        "mcp__${name}__xerj_map"
        "mcp__${name}__xerj_status"
        "mcp__${name}__xerj_memory_recall"
        "mcp__${name}__xerj_memory_store"
        "mcp__${name}__xerj_brain_overview"
        "mcp__${name}__xerj_brain_ego"
        "mcp__${name}__xerj_brain_link"
        "mcp__${name}__xerj_brain_unlink"
        "mcp__${name}__xerj_facts_ask"
      ];

in
{
  inherit
    name
    port
    url
    hubHost
    hubUrl
    tunnelPort
    isHub
    useTunnel
    dataDirSpec
    timeoutMs
    launcher
    migrateScript
    guidance
    guidanceSearchOnly
    ;

  guidanceMcp = renderMcp guidance;
  guidanceMcpSearchOnly = renderMcp guidanceSearchOnly;
}
