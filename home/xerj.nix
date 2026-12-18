# Shared values for XERJ: local AI-native search engine, shared agent memory
# (`/_memory/{ns}`), second-brain graph (`/_graph`), and Query-1 neurosymbolic
# facts engine (`/_facts`). One `xerj` systemd user service owns the data
# directory on loopback port 9200, and every harness connects via the `xerj mcp`
# stdio wrapper below.
#
# Replaces both `zvec-grep` (workspace hybrid search) and `agent-memory`
# (`mcp-server-memory` behind `mcp-proxy`). Imported by `home/agents.nix` so
# the daemon unit, migration unit, per-harness MCP registrations, and standing
# guidance cannot drift.
{
  lib,
  pkgs,
}:
let
  name = "xerj";
  port = 9200;
  url = "http://127.0.0.1:${toString port}";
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

  # Rendered into each harness's standing instructions. opencode names MCP
  # tools `<server>_<tool>`; dsh and Qwen Code name them `mcp__<server>__<tool>`.
  guidance = ''
    ## XERJ (search, shared agent memory, and facts)

    A local `xerj` daemon runs on `${url}` with XERJ Query-1 enabled, and the
    `xerj` MCP server (plus the `xerj` CLI on PATH) is shared by every harness
    on this machine.

    ### Workspace search and reference coding
    - Use native Grep / `rg` when an exact literal, regex, path, or exhaustive occurrence list is sufficient.
    - Use `${name}_xerj_search` (plain string `query` ranks definitions first), `${name}_xerj_def` (symbol definitions), `${name}_xerj_semantic_search` / `${name}_xerj_hybrid_search`, `${name}_xerj_batch_search`, and `${name}_xerj_map` for conceptual/hybrid search, cross-file discovery, or exploring autoindexed corpora.
    - To index a project folder for search, run `xerj autoindex <folder> --prefix <name>` via shell (keep `--prefix` distinct per project). Check `${name}_xerj_status` if unsure what is indexed.
    - Never delete an index you did not create in the current session.

    ### Shared agent memory (`/_memory/default`)
    - `${name}_xerj_memory_recall { namespace: "default", query, hybrid: true }` — recall durable facts, preferences, decisions, and conventions.
    - `${name}_xerj_memory_store { namespace: "default", text, metadata? }` — store durable, user-relevant facts (not transient chatter). Recall before writing to avoid duplicates.
    - `${name}_xerj_brain_overview` / `${name}_xerj_brain_ego` / `${name}_xerj_brain_link` / `${name}_xerj_brain_unlink` — evidence-backed links between indexed documents.
    - `${name}_xerj_facts_ask { namespace, question }` — query structured facts stored under `/_facts/<namespace>` via XERJ Query-1.
    - On this machine XERJ's `default` memory namespace is *the* shared durable memory across every harness, so a fact worth keeping belongs here rather than in a harness-local file.

    ### Memory layers (split by audience)
    - **Canonical / human-facing memory — Obsidian vault (`~/Documents/notes`, XERJ prefix `notes`)**: autoindexed and watched into XERJ. Holds architecture docs, project specs, runbooks, decisions, and curated summaries as Markdown. Query it with `${name}_xerj_search` using `prefix: "notes"`, or `${name}_xerj_hybrid_search` using `index: "notes-*"` (CLI: `xerj search --prefix notes "<query>"`) for semantic/hybrid hits and exact `path:line` passages without loading whole files.
    - **Working / agent-facing memory — XERJ `/_memory/{namespace}` and `/_facts/{namespace}`**: `${name}_xerj_memory_store` / `${name}_xerj_memory_recall` for high-frequency episodic learnings and per-agent/per-task notes (shared namespace `default`); `${name}_xerj_facts_ask` for structured facts. Agents read/write it automatically; humans rarely hand-edit it.
    - Rule of thumb: if a human would want to read or edit it, write a Markdown note in the vault; if an agent recalls or overwrites it mechanically, use XERJ memory/facts. Do not duplicate content across layers.
  '';
in
{
  inherit
    name
    port
    url
    dataDirSpec
    timeoutMs
    launcher
    migrateScript
    guidance
    ;

  # The `mcp__<server>__<tool>` rendering (dsh, Qwen Code, pi-mcp-adapter).
  guidanceMcp =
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
      ]
      guidance;
}
