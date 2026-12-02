# ontrop

**Emacs for AI Agents — a sub-1 MB live Janet Lisp image with `scope`/`dispose!` and Fiber time-travel.**

A single self-contained binary (`994,584 B`, < 1 MiB on macOS arm64) plus system
`curl` for HTTPS. It embeds its own compressed Janet source tree and built-in
`ontrop-evolve` skill directly inside the executable and wires them into Janet's
native `module/loaders`. No Node, no Bun, no QuickJS, no runtime build step,
and no external `src/` directory required.

---

## Why `ontrop`?

This project fuses four ideas: **Pi's minimalism** (a small tool loop, a
session tree, zero ceremony), **DeepSeek Harness's effect-driven
reversibility**, **Emacs's live Lisp image** (every user grows their own
dialect in `~/.ontrop/mods/*.janet`), and **Cordis's token-tracked
`scope`/`dispose!`** (non-LIFO precise teardown).

> If the whole agent harness lives inside an embeddable Lisp (Janet), how much
> TypeScript/Node scaffolding collapses into language primitives?

Four things collapse:

- **A 4-primitive kernel** (`src/kernel/core.janet`): `scope`/`dispose!`,
  late-bound `defun`/`advice!`/`revert!`, `yield` effect chains, and
  token-tracked `reg/*` registries.
- **No DI ceremony**: core, provider, REPL, and frontend modules under
  `src/mods/` are plain Janet modules with `(defn init! [ctx] ...)` loaded
  inside named scopes.
- **Native source & capability sandbox**: `make-env` (`src/mods/core/sandbox.janet`)
  strips `os`/`file`/`net`/`ffi` for untrusted code, while `~/.ontrop/mods/`
  and `,expr` evaluate in the live Janet environment (`src/kernel/env.janet`)
  with direct `(source ...)` introspection into the embedded tree.
- **Mind + World execution branching**: a suspended Fiber (closures, stack,
  `ctx`) can be `marshal`ed to `.jimage` and resumed with a different tool
  result — and `advice!` on `snapshot/take` + `snapshot/resume` can pair it
  with temporary-index `git write-tree` world snapshots
  (`examples/world-time-travel.janet`).

---

## 30-Second Taste

Drop a plain Janet file into `~/.ontrop/mods/custom-picker.janet` (or run
`ontrop evolve` / `/evolve`) to wrap any `defun` live, without rebuilding:

```janet
# ~/.ontrop/mods/custom-picker.janet
(advice! 'picker/render-lines
         (fn [orig c pk width]
           (array/concat @["  [CUSTOM HEADER]"] (orig c pk width))))
```

Unload or roll it back non-LIFO at any time without disturbing other mods:

```janet
, (dispose! :mod/custom-picker)   # cleanly removes only this scope's advice
```

Or intercept an algebraic effect to change agent policy without touching the
core loop or adding a tool (`examples/candidates/context-trim.janet`):

```janet
(intercept ctx :llm/complete
           (fn [payload next _ctx]
             (def msgs
               (map (fn [m]
                      (if (= :tool (m :role))
                        (merge m {:content (truncate (or (m :content) "") 500)})
                        m))
                    (payload :messages)))
             (next (merge payload {:messages msgs}))))
```

---

## Core Runtime Primitives

### 1. 4-Primitive Live Kernel (`src/kernel/core.janet`)

Everything in `ontrop` sits on four small primitives:

- **`scope` / `dispose!`**: every registration, effect handler, interceptor,
  `defun`, `advice!`, and `on-dispose!` hook records a token under the active
  scope. Disposing `:mod/a` removes only `:mod/a`'s hooks and restores prior
  values even if `:mod/b` loaded afterwards (non-LIFO teardown).
- **`defun` / `advice!` / `revert!`**: late-bound functions dispatch through
  live slots, so wrapping `picker/render-lines`, `snapshot/take`, or
  `theme/human-tokens` takes effect immediately in running code.
- **`handle` / `intercept` / `dispatch`**: algebraic effects built on Janet
  `yield` and `resume`.
- **`reg/add!` / `reg/get` / `reg/list`**: token-tracked registries for
  `:tools`, `:commands`, `:skills`, `:prompt/sections`, `:repl/keys`,
  `:repl/prompt-segments`, `:repl/completers`, and `:cli/subcommands`.

### 2. Mind + World Execution-State Branching

An agent turn is a Fiber yielding algebraic effects:

```text
agent Fiber ──yield [:effect tag payload]──▶ core/dispatch chain
      ▲                                          │
      └──────────── resume(result) ◀─────────────┘
```

Because the Fiber is parked at a `yield`, `snapshot/take` freezes the live
continuation (`marshal` to `~/.ontrop/snapshots/*.jimage`), and
`snapshot/resume` can replay or branch from that instant with a fabricated tool
result (`examples/time-travel.janet`).

Because `snapshot/take` and `snapshot/resume` are themselves `defun`s, a
25-line `advice!` can pair each Fiber snapshot with a temporary-index
`git write-tree` snapshot (`examples/world-time-travel.janet`) so counterfactual
branches materialize and mutate files in isolation without touching your real
git index.

### 3. Streaming REPL, Zero Terminal Hijack

Natural language, `/command`, `,expr`, `!cmd`, and `@file` share one input
surface in the native terminal stream:

- plain text talks to the model (and queues steering input mid-turn);
- `/snap`, `/snapshots`, `/restore`, `/tree`, `/rewind`, `/fork`, `/resume`,
  `/mods`, `/evolve`, `/rollback`, `/skills`, `/rules`, `/effort`, `/ctx`,
  `/compact`, `/undo` are scope-registered commands;
- `, (+ 20 22)` or `, (defn cow [] "moo")` evaluates in the persistent live
  REPL `env` prototype chain — plus direct source introspection:
  ```text
  , (sources)                                  # list embedded source files
  , (source "src/mods/core/agent-loop.janet")  # read a real module
  , (find-source "defun")                      # locate definitions
  ```
- `!git diff` runs a shell command and records its output in the shared
  session.

No alternate screen, no scrollback takeover. When a turn runs, the prompt bar
is the only transient line; output streams above it.

### 4. Self-Evolution: Mechanism vs. Policy

`ontrop` separates **kernel mechanism** from **evolution policy**:

- **Plain-file persistence (`src/kernel/mods.janet`)**: user and agent-written
  mods live as readable `.janet` files in `~/.ontrop/mods/*.janet` (loaded at
  boot unless `--safe`, like `emacs -Q`).
- **Trial gate & `.history/` rollback**: `mods/save-mod!` can trial-run a
  candidate with a `:test` assertion inside `:trial/mod` (disposed immediately
  if it fails, leaving live state untouched), back up the previous version to
  `~/.ontrop/mods/.history/`, and hot-load the new scope. `rollback` /
  `disable` revert at any time.
- **Deterministic baseline (`src/mods/core/evolve.janet`)**: `evolve/evaluate`
  runs built-in mock scenarios against a cloned runtime context (`examples/self-evolve.janet`).
- **Read-only mode (`--no-evolve`)**: keeps introspection (`/mods`, `/tree`,
  `/sessions`, `,expr`) while withholding `evolve` / `rollback` tools and
  commands.

### 5. `AGENTS.md` Instructions & Agent Skills

- **Instructions (`src/mods/core/instructions.janet`)**: discovers
  `~/.agents/AGENTS.md` → `~/.ontrop/AGENTS.md` → git-root to `cwd`
  `AGENTS.md`/`CLAUDE.md`, with recursive `@include` expansion (`/rules`).
- **Skills (`src/mods/core/skills.janet`)**: Agent Skills (`SKILL.md`
  progressive disclosure index + `skill` tool + `/skills`) with optional
  hybrid `mod.janet` mounted inside `(core/scope :skill/<name> ...)` and
  disposed on unload. Includes the embedded `ontrop-evolve` skill
  (`src/skills/ontrop-evolve/SKILL.md`).

---

## Quick Start

### Build from source

```bash
# requirements: cc, python3, curl/tar (first run fetches Janet 1.43.1)
sh tools/build.sh
# -> build/ontrop (994,584 B single binary with compressed embedded src/)
```

### Install a release binary

Homebrew:

```bash
brew install QiuYi111/tap/ontrop
```

One-line installer (jsDelivr first, GitHub Releases fallback; `--mirror github`
or `--mirror jsdelivr` to force):

```bash
curl -fsSL https://raw.githubusercontent.com/QiuYi111/ontrop/main/install.sh | sh
ontrop
```

npm:

```bash
npm install -g ontrop
# or run without installing
npx ontrop
```

Use **one** install method (`install.sh` writes to `~/.local/bin`, which often
precedes `/opt/homebrew/bin` in `PATH`).

### Offline, no API key

```bash
# one-shot mock turn
./build/ontrop --provider mock --script examples/mock-hello.janet -p "hi"

# piped live REPL evaluation
printf ', (defn hi [] "ok")\n, (hi)\n/quit\n' | ./build/ontrop --provider mock --no-color --no-setup --safe

# escape hatch (skip ~/.ontrop/init.janet & ~/.ontrop/mods/*.janet, like emacs -Q)
./build/ontrop --safe

# read-only mode (disable evolve & rollback tools/commands)
./build/ontrop --no-evolve

# auto-snapshot suspended Fiber on turn/tool errors
./build/ontrop --auto-snap
```

### Runnable Examples

```bash
.build/janet-1.43.1/build/janet examples/effects-demo.janet
.build/janet-1.43.1/build/janet examples/time-travel.janet
.build/janet-1.43.1/build/janet examples/world-time-travel.janet
.build/janet-1.43.1/build/janet examples/self-evolve.janet
.build/janet-1.43.1/build/janet examples/evolve-picker.janet
.build/janet-1.43.1/build/janet examples/evolve-loop.janet
```

Candidate mods in `examples/candidates/` (`wordcount.janet`,
`wordcount-v2.janet`, `context-trim.janet`, `broken-denies-read.janet`) can be
tested live with `./build/ontrop evolve <file>`.

---

## Architecture

| Layer | Concept | Path |
| --- | --- | --- |
| Kernel | `scope`/`dispose!`, `defun`/`advice!`, effects, `reg/*` | `src/kernel/core.janet`, `src/kernel/effects.janet` |
| Kernel | Live Janet `env` & native `module/loaders` | `src/kernel/env.janet`, `src/kernel/sources.janet` |
| Kernel | `~/.ontrop/mods/*.janet` & Fiber `.jimage` snapshots | `src/kernel/mods.janet`, `src/kernel/snapshot.janet` |
| Core Mods | Config, session tree, LLM SSE (`curl`), context, loop | `src/mods/core/*.janet` |
| Core Mods | `AGENTS.md` loader, `SKILL.md` skills, `sandbox`, `evolve`, `auto-snap` | `src/mods/core/{instructions,skills,sandbox,evolve,auto-snap}.janet` |
| Provider Mods | Endpoint/routing adapters (e.g. `opencode`) | `src/mods/providers/*.janet` |
| REPL Mods | Raw `stty` driver, theme, editor, prompt-line, markdown, picker, completion, commands, live | `src/mods/repl/*.janet` |
| Frontends | Setup wizard, extensible CLI (`:cli/subcommands`), `-p` print, `--json` RPC | `src/mods/frontends/*.janet` |
| Embedded Skill | Self-evolution guide shipped in binary | `src/skills/ontrop-evolve/SKILL.md` |

### Measured (`0.6.0`, macOS arm64, mock provider)

| Metric | Value |
| --- | --- |
| arm64 single binary (with compressed embedded `src/` + `SKILL.md`) | **994,584 B** |
| `ontrop --version` cold start (median of 30) | **5.06 ms** |
| first REPL prompt (PTY, median of 5) | **26.06 ms** |
| idle REPL RSS | **5.5 MB** |
| one mock turn peak RSS | **10.8 MB** |

`python3 tools/bench.py` reproduces these locally with no network or API key.

Tests: `.build/janet-1.43.1/build/janet tests/run.janet` (6 E2E suites covering
the kernel, instructions/skills, LLM context, persistent mods, Mind+World
snapshots, and a real PTY interactive REPL).

---

## Honest Boundaries

1. **Transport and footprint.** There is no TLS stack inside the binary; HTTPS
   is delegated to system `curl`. The sub-1 MB figure excludes the OS TLS stack
   and libc.
2. **Capability isolation, not resource isolation.** `make-env`
   (`src/mods/core/sandbox.janet`) strips `os`/`file`/`net`/`ffi` for
   `sandbox-exec`, while `~/.ontrop/mods/` and `,expr` run in the full live
   Janet environment (like Emacs init files). Neither bounds CPU loops or
   memory allocation — use `bash` timeouts or `--safe` when needed.
3. **Mechanism is not proven intelligence.** Built-in regression scenarios and
   `:test` gates are safety rails, not proof of open-ended recursive
   self-improvement with a real model.
4. **Mind + World boundary.** Fiber `marshal` freezes the Janet continuation,
   and `git write-tree` can snapshot a repo worktree, but neither snapshots
   external APIs, databases, or live child processes.
5. **Current scope.** `0.6.0` focuses on the CLI, streaming REPL, and `--json`
   RPC (there is no built-in web console). Release builds strip Janet core
   docstrings (`(doc map)` is unavailable) while keeping the full embedded
   `ontrop` source tree readable via `(source ...)`. macOS release binaries are
   unsigned.

---

## Name

**ontrop** = Greek *on* (ὄν, being / live state) + *tropos* (τρόπος, turn /
reversible mode). State itself is reversible.
