# hermes-bwrap

Bubblewrap sandbox control for Hermes Agent, modeled after `@codebam/dsh-bwrap`: a `/bwrap` command family, an explicit `bwrap` tool, and `tool_execution` middleware that jails regular `terminal` tool calls.

## What it does

- Intercepts regular `terminal` tool calls via `tool_execution` middleware and runs each command in a fresh bubblewrap jail (synthetic `$HOME`, read-only host toolchains, writable workspace, no network by default) whenever enabled (`wrap_terminal: true`).
- Exposes an explicit `bwrap` tool for per-call `network`, `read_only`, or `timeout_ms` / `timeout` overrides.
- Switches the session's jail mode (`read-only`, `workspace-write`, `danger-full-access`) with `/bwrap on | off | read-only | guard <mode>`.
- Runs one-off strict commands with `/bwrap run [--net] [--offline] [--ro] <command>` and checks host readiness with `/bwrap doctor`.

## Usage

```text
/bwrap status
/bwrap on                      # workspace-write jail for terminal calls in this session
/bwrap off                     # disable terminal jail for this session
/bwrap read-only               # read-only workspace jail
/bwrap net on|off              # toggle default network for jailed runs
/bwrap run -- echo hello       # one run in the strict jail
/bwrap doctor                  # check bwrap, userns, overlayfs, nix store, DNS, probe
```

## Configuration

Settings live under `plugins.entries.bwrap.settings` in `config.yaml`:

| Field | Default | Meaning |
|---|---|---|
| `bwrap_path` | `bwrap` | Binary path; falls back to `/run/current-system/sw/bin/bwrap`. |
| `state_dir` | `~/.local/state/agent-sandbox` | Sandbox-owned caches, never the host's caches. |
| `wrap_terminal` | `true` | Intercept regular `terminal` tool calls in a fresh `bwrap` jail. |
| `default_network` | `false` | Default network posture for jailed runs. |
| `allow_user_namespaces` | `false` | Allow nested user namespaces (needed by Chromium/Electron). |
| `gpu` | `false` | Expose `/dev/dri`, `/dev/kfd`, and `/run/opengl-driver`. |
| `max_output_chars` | `60000` | Output retained per stream. |
| `timeout_ms` | `120000` | Default wall-clock limit in milliseconds. |
