# Shared values for the Obsidian MCP server (server name `obsidian`, vault id
# `notes`): the filesystem-native vault server behind the desktop harnesses,
# the default Hermes profile, and the sandboxed archiver profile. Imported by
# home/agents.nix and home/hermes.nix so the argv, vault path, and standing
# guidance cannot drift between them.
{ config, pkgs }:

let
  vaultId = "notes";
  vaultPath = "${config.home.homeDirectory}/Documents/notes";
in
{
  inherit vaultId vaultPath;

  # The MCP server name is the tool namespace in every harness that mounts
  # it: qwen/dsh/pi render `mcp__obsidian__obsidian_*`, opencode renders
  # `obsidian_obsidian_*`.
  name = "obsidian";

  # Vault id is required by obsidian-mcp v2; each configured vault must
  # already contain `.obsidian` and must be an absolute path.
  argv = [
    "${pkgs.obsidian-mcp}/bin/obsidian-mcp"
    "serve"
    "--vault"
    "${vaultId}=${vaultPath}"
  ];

  guidance = ''
    ## Obsidian vault (obsidian MCP)

    The `obsidian` MCP server works directly on the vault at
    `~/Documents/notes` (vault id `notes`) without a running Obsidian app.
    Tools are `obsidian_list_vaults`, `obsidian_read_note`,
    `obsidian_create_note`, `obsidian_edit_note`, `obsidian_move_note`,
    `obsidian_delete_note`, `obsidian_create_directory`,
    `obsidian_search_vault`, `obsidian_add_tags`, `obsidian_remove_tags`,
    `obsidian_rename_tag`, and `obsidian_manage_tags` (harnesses prefix them
    as `mcp__obsidian__obsidian_*` or `obsidian_obsidian_*`).

    - Vault sections: `Notes/` (curated user notes), `Intake/` (raw captures
      awaiting intake), `Projects/`, `Journal/`, `Infrastructure/`; index is
      `Home.md`.
    - Paths are vault-relative. `.obsidian/` is reserved and inaccessible.
    - Use the `obsidian_*` tools for exact file and tag operations and
      backlink-aware moves; use XERJ (`prefix: "notes"` / `index: "notes-*"`)
      for semantic and hybrid search over the vault.
    - Deleted notes go to `.obsidian-mcp/trash` by default; do not bypass
      that with a hard delete unless the user explicitly asks.
  '';
}
