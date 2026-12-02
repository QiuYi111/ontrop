---
name: ontrop-harness
description: ontrop architecture, codebase topology, cross-module contracts, 4-primitive kernel, REPL prefixes, and native tool discipline.
---

# `ontrop` Topology & Contracts (~74k tokens total `src/`)

`ontrop` is a live Janet Lisp image inside named scopes on 4 kernel primitives (`src/kernel/core.janet`):
1. **`scope` / `dispose!`** — non-LIFO token-tracked teardown of hooks, registrations, and `defun`s.
2. **`defun` / `advice!` / `revert!`** — late-bound functions wrappable at runtime without restart.
3. **`handle` / `intercept` / `dispatch`** — algebraic effects via `yield`/`resume`.
4. **`reg/add!` / `reg/get` / `reg/list`** — registries (`:tools`, `:commands`, `:skills`, `:prompt/sections`, `:repl/keys`, `:repl/completers`, `:cli/subcommands`).

## Boot & Dataflow Topology
- **Boot (`main.janet`)**: `:core/*` → `:provider/*` → `:repl/*` → `:frontend/*` → `~/.ontrop/mods/*.janet` (unless `--safe`).
- **Turn loop**: `repl.janet` → `:agent/turn` (`mods/core/agent-loop.janet`) → `:ctx/build` (`mods/core/context.janet`, returns `{:messages :tools}`) → `:llm/complete` (`mods/core/llm.janet`) → `:tool/exec` (`mods/core/tools.janet`) → `:session/append` (`mods/core/session.janet`).
- **Key contracts**:
  - `:llm/complete` streams `:ui/delta` & `:ui/thinking` directly unless `:ui/*` handlers are cleared.
  - `clone-ctx` shallow-copies `:handlers` & `:registries` — strip `:ui/*` keys on the clone for silent/isolated LLM calls, and never call `:session/append` for ephemeral side queries.
  - `/cmd` `:run [ctx args]` returns a string printed by `repl.janet` (never appended to `:session`).
  - `,expr` runs `:live/eval` (`mods/repl/live.janet`) inside `:eval/rent` scope (cleared by `/eval-clear`); `eval` tool also runs inside `:eval/rent`.
  - Mods may `(import mods/repl/theme :as theme)` etc. directly via embedded `module/loaders`.

## One-Call Source Inspection (`source` tool — do NOT read files one-by-one)
- `source {bundle: "repl"}` (~19k tok) — `mods/repl/*.janet` (`repl`, `commands`, `live`, `markdown`, `editor`, `prompt-line`, `picker`, `theme`, `driver`, `completion`).
- `source {bundle: "core"}` (~30k tok) — `mods/core/*.janet` (`agent-loop`, `context`, `llm`, `tools`, `session`, `evolve`, `config`, `skills`, `instructions`, `sandbox`).
- `source {bundle: "kernel"}` (~12k tok) — `kernel/*.janet` (`core`, `effects`, `env`, `mods`, `snapshot`, `sources`, `paths`, `json`, `util`).
- `source {bundle: "all"}` (~74k tok) — entire `src/` in topological order; or `source {paths: ["mods/core/llm.janet", ...]}` for multiple specific files.
- Reserve `bash` for builds, tests, git, and external CLIs.
