---
name: ontrop-harness
description: ontrop architecture, 4-primitive kernel (scope/dispose!, defun/advice!, yield effects, reg/*), REPL prefixes (/cmd, ,expr, !cmd), module map, and native tool discipline. Read when orienting to or working inside ontrop.
---

# `ontrop` Architecture & Mental Model

`ontrop` is a live Janet Lisp image with reversible state. Everything runs inside named scopes on 4 kernel primitives (`src/kernel/core.janet`):
1. **`scope` / `dispose!`** — non-LIFO token-tracked teardown of hooks, registrations, and `defun`s.
2. **`defun` / `advice!` / `revert!`** — late-bound functions wrappable at runtime without restart.
3. **`handle` / `intercept` / `dispatch`** — algebraic effects via Janet `yield`/`resume` (`:agent/turn`, `:ctx/build`, `:llm/complete`, `:tool/exec`, `:live/eval`, `:ui/*`).
4. **`reg/add!` / `reg/get` / `reg/list`** — extensible registries (`:tools`, `:commands`, `:skills`, `:prompt/sections`, `:repl/keys`, `:repl/completers`, `:cli/subcommands`).

## Module Map (embedded in binary via `module/loaders`)
- `kernel/` — `core.janet`, `effects.janet`, `env.janet`, `mods.janet`, `snapshot.janet`, `sources.janet`, `paths.janet`, `json.janet`, `util.janet`
- `mods/core/` — `agent-loop.janet`, `context.janet`, `instructions.janet`, `skills.janet`, `tools.janet`, `evolve.janet`, `llm.janet`, `session.janet`, `config.janet`, `sandbox.janet`
- `mods/repl/` — `repl.janet`, `live.janet` (`,expr` persistent `:repl/live-env`), `commands.janet`, `editor.janet`, `picker.janet`, `prompt-line.janet`, `theme.janet`, `driver.janet`, `markdown.janet`, `completion.janet`
- `mods/frontends/` — `cli.janet`, `print.janet`, `jsonrpc.janet`, `setup.janet`

## REPL Input Prefixes
- Plain text: talk to model (or steer mid-turn).
- `/cmd`: slash command from `:commands` registry.
- `,expr`: evaluate Janet in persistent `:repl/live-env` via `:live/eval` effect.
- `!cmd`: run shell and record output in session.
- `@path`: file completion.

## Context Compiler & Tool Discipline
- `:prompt/sections` splits `:layer :static` (cached prefix: `:identity`, `:builtin-skills`, `:instructions`) from `:layer :dynamic` (suffix: `:external-skills`, `:environment`).
- `skills/select` and `instructions/select` are `defun`s — wrap either with `advice!` to customize filtering/ranking.
- **Tool discipline**: use `read` / `grep` / `glob` for workspace files, `source` (`{}`, `{symbol}`, `{path, offset, limit}`) for `ontrop`'s own source, `mods` for live scopes/fns, and `eval` for live Janet. Reserve `bash` for builds, tests, git, and external CLIs.
