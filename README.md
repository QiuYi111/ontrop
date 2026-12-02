# ontrop

**A < 1 MB coding agent that rewrites itself while you talk to it.**

One single file (**1.0 MB**). Starts in **5 ms**. Uses **5.5 MB RAM**. No Node, no Python, no Docker, no build step.

Ask it for a new command, a custom shortcut, a new tool, or a different prompt rule — it reads its own embedded source code, writes a small plain-text mod, tests it, activates it live without restarting, and can roll back any change cleanly.

```bash
# macOS (Homebrew)
brew install QiuYi111/tap/ontrop

# or npx
npx ontrop

# or one-line installer
curl -fsSL https://raw.githubusercontent.com/QiuYi111/ontrop/main/install.sh | sh
```

*(Use one install method so binaries on `PATH` don't shadow each other.)*

---

## What makes `ontrop` different?

### 1. Shape your agent just by talking to it

Most coding agents ship as a fixed app. Extending them means writing boilerplate plugins, installing dependencies, compiling, and restarting.

In `ontrop`, the agent can inspect its own source code (packed right inside the 1 MB binary) and patch itself live:

```text
ontrop [model · 0/800k] ❯ Add a /standup command that summarizes my git commits from today
  ✓ evolve  ~/.ontrop/mods/standup.janet · tested & loaded live
Done. Try /standup now — it will still be there next time you open ontrop.
```

- Every change lives as a readable file in `~/.ontrop/mods/` (never an opaque black box).
- Every edit can run a trial test first — if it fails, your live session is untouched.
- Previous versions are backed up automatically: `/rollback <name>` undoes a change, and `ontrop --safe` always boots clean.
- Over time, `ontrop` grows into **your** personal coding agent, shaped around your own workflow.

### 2. Real execution time-travel (not just "undo message")

Other agents can only rewind chat history. `ontrop` can freeze a **running** turn mid-execution — stack, memory, and pending tool call — to a tiny file (~126 KB), then resume two different futures from that exact instant:

- `/snap` before a risky step, `/restore` to branch from it;
- `--auto-snap` automatically freezes state when a turn or tool fails so you can replay it;
- Pair snapshots with temporary-index `git write-tree` (`examples/world-time-travel.janet`) so parallel branches mutate files in complete isolation without touching your real git index.

### 3. Stays out of your terminal's way

No full-screen TUI hijacking your terminal. Native scrollback, text selection, copy-paste, and `tmux` all keep working.

One clean input bar handles everything:
- **Plain text** — chat with the model, or steer it while a turn is still running;
- **`/command`** — `/help`, `/resume`, `/tree`, `/undo`, `/snap`, `/mods`, `/evolve`, `/rollback`, `/skills`, `/effort`;
- **`!cmd`** — run a shell command and keep its output in shared context;
- **`,expr`** — run live code directly in the agent's own runtime;
- **`@file`** — fast file completion;
- **`Ctrl+O`** — expand or fold tool outputs on the fly.

### 4. Works with your `AGENTS.md` and Skills out of the box

- Automatically loads layered `AGENTS.md` / `CLAUDE.md` files (with `@include`).
- Supports Agent Skills (`SKILL.md` + optional live code), and **recommends only relevant skills per turn** instead of dumping 80+ unrelated skills into every prompt.
- Even the skill recommendation and instruction filtering rules can be changed live.

---

## Try it offline (no API key needed)

```bash
# one-shot mock run
ontrop --provider mock --script examples/mock-hello.janet -p "hi"

# interactive REPL without an API key
ontrop --provider mock --no-setup --safe

# read-only mode (disable self-modification)
ontrop --no-evolve
```

---

## Measured (`0.6.0`, macOS arm64)

| Metric | Value |
| --- | --- |
| Single binary (with compressed source inside) | **1.0 MB** (`1,027,616 B`) |
| Cold start (`ontrop --version`, median of 30) | **5.1 ms** |
| First REPL prompt (PTY, median of 5) | **26.1 ms** |
| Idle REPL memory (RSS) | **5.5 MB** |
| Peak memory during a turn (RSS) | **10.8 MB** |

Reproduce locally with `python3 tools/bench.py` (no API key or network required).

---

## How it works (for the curious)

Instead of bundling a 100 MB JavaScript or Python runtime, `ontrop` is built on **[Janet](https://janet-lang.org/)** (a tiny embeddable Lisp with resumable Fibers) and a 4-primitive kernel (`src/kernel/core.janet`):

1. **`scope` / `dispose!`** — every tool, command, hook, or patch tracks a cleanup token, so unloading one mod cleanly removes only its changes without disturbing anything else.
2. **`defun` / `advice!`** — core functions are late-bound and wrappable at runtime.
3. **`yield` effects** — the agent loop yields structured effects (`:llm/complete`, `:tool/exec`, `:live/eval`, `:ui/*`), which makes both interception and mid-turn Fiber snapshots natural.
4. **Embedded source** — the entire `src/` tree is DEFLATE-compressed into the binary and wired into Janet's native `module/loaders`, so both you (`, (source "mods/core/agent-loop.janet")`) and the agent can inspect the real running code anywhere.

A real mod in `~/.ontrop/mods/` is just a few lines of plain Janet — for example, trimming long tool outputs before they reach the model (`examples/candidates/context-trim.janet`):

```janet
(intercept ctx :llm/complete
  (fn [payload next _ctx]
    (def msgs (map |(if (= :tool ($ :role))
                      (merge $ {:content (truncate (or ($ :content) "") 500)})
                      $)
                   (payload :messages)))
    (next (merge payload {:messages msgs}))))
```

### Build from source & examples

```bash
# requires: cc, python3, curl/tar (first run fetches Janet 1.43.1)
sh tools/build.sh

# run all 6 E2E test suites
.build/janet-1.43.1/build/janet tests/run.janet

# offline demos
.build/janet-1.43.1/build/janet examples/effects-demo.janet
.build/janet-1.43.1/build/janet examples/time-travel.janet
.build/janet-1.43.1/build/janet examples/world-time-travel.janet
.build/janet-1.43.1/build/janet examples/self-evolve.janet
.build/janet-1.43.1/build/janet examples/evolve-picker.janet
.build/janet-1.43.1/build/janet examples/evolve-loop.janet
```

<details>
<summary>Codebase layout</summary>

| Layer | What's inside | Path |
| --- | --- | --- |
| Kernel | `scope`/`dispose!`, `defun`/`advice!`, effects, `env`, `mods`, `snapshot`, `sources` | `src/kernel/*.janet` |
| Core Mods | Agent loop, cache-aware context compiler, `AGENTS.md`, skills, tools, LLM SSE, session tree, `evolve` | `src/mods/core/*.janet` |
| REPL Mods | Raw `stty` driver, editor, theme, markdown, `Ctrl+O` expand, picker, completion, commands, `,expr` | `src/mods/repl/*.janet` |
| Frontends | CLI, `-p` print mode, `--json` RPC, setup wizard | `src/mods/frontends/*.janet` |
| Built-in Skills | `ontrop-harness` & `ontrop-evolve` shipped inside the binary | `src/skills/*/SKILL.md` |

</details>

---

## Honest Boundaries

- **Uses system `curl` for HTTPS.** The 1 MB size does not bundle a TLS stack or libc.
- **Live mods run with your permissions.** Just like shell scripts or editor configs, `~/.ontrop/mods/` has full access to your environment. Use `--no-evolve` for read-only mode or `--safe` to boot without user mods.
- **Safety rails, not magic intelligence.** Trial tests and regression checks catch broken edits; they do not guarantee an agent improves forever on its own.
- **Snapshots freeze the agent (and git files), not the outside world.** External APIs, databases, and background processes cannot be rewound.
- **macOS release binaries are unsigned.** The curl installer removes the quarantine attribute automatically; Linux users can build from source in seconds with `sh tools/build.sh`.

---

## Name

**ontrop** = Greek *on* (ὄν, being / live state) + *tropos* (τρόπος, turn / reversible mode). State itself is reversible.
