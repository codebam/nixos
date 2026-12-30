# PsychoScript for Hermes Agent

A confined, resumable JavaScript bytecode VM (PsychoScript) plugin for Hermes Agent Code Mode, inspired by https://anoma.ly/notes/codemode/ and https://github.com/anomalyco/psychoscript.

Pure Python, zero external dependencies.

## Tools

- `psychoscript_execute(code, timeout_ms=30000)` — Compiles a strict-mode JavaScript subset to bytecode and executes it on a confined stack VM with access to registered Hermes tools (`tools.terminal({ command, workdir })`, `tools.shell.exec({ command, cwd, timeout_ms })`, `tools.<name>({...})`, `tools.<namespace>.<name>({...})`, `tools.call(name, args)`) and lazy tool discovery (`search(query)` / `tools.search(query)`), up to `timeout_ms=600000`.
- `psychoscript_resume(snapshot, timeout_ms=30000)` — Resumes a suspended run from its build-pinned base64 snapshot (`zlib` + JSON).
- `psychoscript_search(query, limit=10)` — Field-weighted BM25 search over the Hermes tool catalog.

## Features

- Lexer, recursive-descent parser, and bytecode compiler for strict-mode JS (`let`/`const`/`var`, functions & arrow functions, closures, `if`/`else`, `while`, `for`, `for..of`, `for..in`, `break`/`continue`, `try`/`catch`/`finally`, `throw`, template literals, spread, optional chaining `?.`, nullish coalescing `??`, `await`, `console.log`/`warn`/`error`, `Math`, `JSON`, `Object`, `Array`, `String`, `Number`).
- Resumable stack VM with flat serialized environments and build-hash-pinned snapshots (`to_bytes` / `from_bytes`).
- Auto-parses JSON string tool outputs into native objects/arrays inside scripts.
- Field-weighted BM25 tool search (name > namespace > description > params).
- Static display previews (`tool_display.py`): extracts shell commands (and, when none, other tool calls) from a program so Hermes tool rows read e.g. `nix flake prefetch ...` instead of `Psychoscript Execute`. Pure text analysis; it never executes the program.

## Disclosure

- **Ambient access:** None. The VM exposes no `fs`, `process`, timers, `eval`, or network access. The only outside access is through explicitly injected host functions (`tools.*` and `search`).
- **Credentials & network:** This plugin reads no credentials and makes no network requests of its own; any tool invoked from inside a script runs with the same permissions and behavior as calling that Hermes tool directly.
- **Stored data:** None. Snapshots are returned inline to the caller.
- **Background threads:** None.
