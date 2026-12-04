# ontrop

**A 0.94 MiB live-programmable coding agent in Janet Lisp.**

> *Ordinary agents use tools to finish tasks. `ontrop` treats itself as rollbackable data.*

```text
Every sufficiently complicated TypeScript coding agent contains an ad-hoc,
informally-specified, 200 MB reimplementation of half of Lisp.

ontrop skips the middleman.
```

**One single binary (`981,736 B`) carrying its own compressed source tree.**
Starts in **5.8 ms**. Idles at **7.1 MB RSS**. No Node, no Python, no Docker, no build step.

```bash
# macOS (Homebrew)
brew install QiuYi111/tap/ontrop
# or npx
npx ontrop
# or one-line installer
curl -fsSL https://raw.githubusercontent.com/QiuYi111/ontrop/main/install.sh | sh
```

*(Pick one install method so binaries on `PATH` don't shadow each other.)*

---

## Three Things Only a Live Lisp Harness Can Do

### 1. Carry its own DNA — and rewrite its own runtime live

Most coding agents are sealed applications with a plugin API bolted onto the side. `ontrop` compresses its entire `src/` tree with DEFLATE right inside the 0.94 MiB binary and wires it straight into Janet's native `module/loaders`.

Anywhere you drop the binary, both you (`, (source "mods/core/agent-loop.janet")`) and the model read the exact running implementation — zero guesswork. Because the harness is built on live `defn` / `advice!`, `scope / dispose!`, and yielded effects — and because every module-level `defn` compiles to a rebindable C cell (see below) — rewriting core agent behavior takes 6 lines of plain Janet (`examples/candidates/context-trim.janet`) — no compile step, no restart:

```janet
# Intercept :llm/complete live to cap noisy tool outputs before they hit the model
(intercept ctx :llm/complete
  (fn [payload next _ctx]
    (def msgs (map |(if (= :tool ($ :role))
                      (merge $ {:content (truncate (or ($ :content) "") 500)})
                      $)
                   (payload :messages)))
    (next (merge payload {:messages msgs}))))
```

Every change lands as a readable file in `~/.ontrop/mods/`, can run a scoped trial test (`:trial/mod`) before activation, rolls back one version (`/rollback <name>`), disables in one shot (`/disable <name>`), or boots stock (`ontrop --safe`).

**Rented code is disposable.** Anything `,expr` or the `eval` tool registers — an interceptor, a command, a tool — belongs to a scope called `:eval/rent`. `/eval-clear` drops all of it without restarting, so a bad experiment never costs you your session. Mods, sessions and the harness itself are untouched. Rentals never touch disk, so a restart already clears them; `/eval-clear` gets you that same reset without paying for it.

*Yes, it ships with layered `AGENTS.md`, `SKILL.md` routing, session trees, and the usual CLI ergonomics — the point is that **even the context compiler and skill router are live mods you can rewrite mid-session**.*

### 2. Branch live state, not just prompt checkpoints

Prompt-boundary checkpoints (like Claude Code's `/rewind`) are great for undoing a turn's chat and built-in editor changes, but they are blind to `bash` side effects (`rm`, `mv`, scripts, generated artifacts) and cannot freeze an in-flight turn mid-execution.

`ontrop`'s loop runs as a suspendable Janet Fiber yielding structured effects. `/snap [tag]` freezes **Mind + World** right before the next tool call: the suspended Fiber (call stack, closures, pending effect — `~126 KB` headless / `~240 KB` REPL) plus the full working tree via temporary-index `git write-tree` — capturing `bash` mutations and uncommitted files **without touching your real `.git/index` or `HEAD`**.

`/restore <name> [redirect...]` rewinds the workspace, resumes the exact suspended Fiber without re-running earlier steps, and lets you inject a counterfactual redirect or alternate tool result to branch two futures in `/tree`. Turn on `--auto-snap` to freeze failed turns automatically into reproducible replay fixtures (`examples/world-time-travel.janet`).

### 3. A Lisp operating table, not a glass-box TUI

Full-screen TUIs put the agent behind glass and break native terminal scrollback, selection, and `tmux`. `ontrop` stays in your native terminal stream and puts you and the agent at the same operating table:

- **Plain text** — talk to the model, or steer it mid-turn while tools are running.
- **`,expr`** — evaluate Janet directly inside the live harness (inspect state, wrap a function with `advice!`, test a hook, keep going).
- **`!cmd`** — run shell commands and keep their output in shared context.
- **`/command`** — mod-registered slash commands (`/snap`, `/restore`, `/evolve`, `/rollback`, `/disable`, `/eval-clear`, `/mods`, `/tree`).

---

## Where `ontrop` Sits

`ontrop` is not trying to out-feature mainstream coding CLIs or GUI terminals. It occupies the narrow niche of a **sub-1 MiB live Lisp runtime** whose internals can be patched mid-session and whose execution state is reversible:

| Axis | Mainstream comparables | `ontrop` |
| :--- | :--- | :--- |
| **Reversibility** | **Claude Code `/rewind`**: automatic prompt-boundary undo for chat + built-in file edits (zero friction for daily coding, blind to `bash` side effects & mid-turn stack) | **Execution-level Mind + World**: mid-turn Fiber continuation + temporary-index `git write-tree` (tracks `bash` mutations; supports counterfactual branching & programmatic replay) |
| **Live extension** | **Pi**: fixed core + fast `jiti` TS hooks (`/reload` rebuilds extensions). **DSH**: Cordis IoC plugin server (broad UI/service plugins; core/dependency changes cascade or restart) | **Live Lisp microkernel**: every module-level `defn` is a rebindable C cell the VM unwraps at the call site, so a swap reaches already-compiled callers; plus `advice!`, `scope / dispose!` surgical unload, `yield` effect interception, and embedded `src/` inside one binary |
| **Footprint** | Node / Electron / Go / Rust runtimes (`50–200+ MB`) | **< 1 MiB binary, ~5.8 ms cold start, ~7.1 MB idle RSS** — light enough to run as a mod-loaded `shell-first` Eshell inside any terminal (`tmux` / Ghostty) |

---

## The 4-Primitive Kernel & RSI Substrate

Instead of a heavy framework, `ontrop` boots a minimal kernel (`src/kernel/core.janet`) out of four primitives:

1. **`scope / dispose!`** — Every tool, command, hook, or patch registers a cleanup token; unloading a mod surgically strips only its own changes.
2. **`defun / advice!`** — Core functions are live C cells, rebindable at runtime, Emacs-style. Every module-level `defn` compiles to an `OntropLiveFn` abstract that the VM unwraps at the call site, so swapping an implementation reaches callers that were already compiled against the old one — no recompile, no restart, no extra stack frame.
3. **`yield` effects** — The loop never touches network, shell, or UI directly; it yields structured effects (`:llm/complete`, `:tool/exec`, `:live/eval`, `:ui/*`), making interception and mid-turn Fiber snapshots native.
4. **Self-hosted source** — Embedded DEFLATE-compressed `src/` mounted on `module/loaders` so introspection and self-modification work from a single standalone file.

### Live definitions, down to the call site

`defn` at module level does not emit a closure bound to a name. It emits a two-stage definition: first an immutable `def` binds the name to a cell whose implementation is still nil, then the body is published into that cell. Because the name already resolves to the cell while the body compiles, **self-recursion goes through the cell too** — `advice!` rewrites a recursive function, not just its outer entry.

The cell is a Janet abstract, not a Janet forwarder. The VM unwraps it in `JOP_CALL` and `JOP_TAILCALL`, so arguments reach the implementation unchanged: `&opt`, `&named`, `& rest`, destructuring and arity errors stay native, and `yield` and tail calls pass through. A call costs one type comparison — measured at 21 ns against 22 ns for a plain `defn`.

```janet
# Any module's function, including one already called a thousand times:
(advice! 'llm/complete (fn [orig payload] (orig (trim-history payload))))
(revert! 'llm/complete)      # back to the unwrapped implementation
```

Definitions survive the image. `make-image` stores each cell as its symbol; `rehydrate-live-fns!` republishes implementations into the process-wide cells on boot, and `/restore` reconnects restored fibers to the same cells, so a rewound turn resumes into whatever code is live *now* rather than a frozen copy.

The bootstrap set — `util`, `core`, `sources` — stays native, because `core` carries the dispatch machinery every live definition calls into. `defn-` stays native too: a nested live definition would re-register on every call. Everything else, including the context compiler and skill router, is live.

For **harness-level RSI research**, these primitives separate **mechanism** (embedded source, isolated trial runs, Fiber replay, surgical rollback) from **policy** — letting you swap proposal, evaluation, and selection strategies (`examples/evolve-loop.janet`, `examples/evolve-picker.janet`) without fighting a 200 MB runtime.

---

## Measured (0.6.9, macOS arm64)

| Metric | Value |
| :--- | :--- |
| Single binary (with compressed `src/` inside) | **0.94 MiB** (`981,736 B`) |
| Cold start (`ontrop --version`, median of 30) | **5.8 ms** |
| First REPL prompt (PTY, median of 5) | **29.3 ms** |
| Idle REPL memory (RSS) | **7.1 MB** |
| Peak memory during a turn (RSS) | **12.4 MB** |

Reproduce locally with `python3 tools/bench.py` (offline, no API key required).

---

## Try Offline & Build from Source

```bash
# one-shot scripted mock run (no API key)
ontrop --provider mock --script examples/mock-hello.janet -p "hi"

# interactive REPL without an API key
ontrop --provider mock --no-setup --safe

# read-only mode (introspection stays; self-modification disabled)
ontrop --no-evolve

# turn ontrop into an AI-native Eshell
ontrop --shell   # or: ontrop evolve examples/shell-first.janet
```

```bash
# build from source (requires: cc, python3, curl/tar; first run fetches Janet 1.43.1)
sh tools/build.sh

# run all 6 E2E test suites (34 tests)
.build/janet-1.43.1/build/janet tests/run.janet

# offline demos
.build/janet-1.43.1/build/janet examples/effects-demo.janet
.build/janet-1.43.1/build/janet examples/time-travel.janet
.build/janet-1.43.1/build/janet examples/world-time-travel.janet
.build/janet-1.43.1/build/janet examples/self-evolve.janet
.build/janet-1.43.1/build/janet examples/evolve-picker.janet
.build/janet-1.43.1/build/janet examples/evolve-loop.janet
```

---

## Codebase Layout

| Layer | What's inside | Path |
| :--- | :--- | :--- |
| **C layer** | `OntropLiveFn` cell + VM unwrap, DEFLATE inflate, binary entry | `c/*.{c,h}` |
| **Kernel** | `scope/dispose!`, live `defn`/`advice!`, effects, env, mods, snapshot, embedded sources | `src/kernel/*.janet` |
| **Core Mods** | Agent loop, cache-aware context compiler, `AGENTS.md`, skills, tools, LLM SSE, session tree, evolve | `src/mods/core/*.janet` |
| **REPL Mods** | Raw `stty` driver, editor, theme, markdown, `Ctrl+O` fold, picker, completion, commands, `,expr` | `src/mods/repl/*.janet` |
| **Frontends** | CLI, `-p` print mode, `--json` RPC, setup wizard | `src/mods/frontends/*.janet` |
| **Built-in Skills** | `ontrop-harness` & `ontrop-evolve` shipped inside the binary | `src/skills/*/SKILL.md` |

---

## Honest Boundaries

- **Delegates HTTPS to system `curl`.** The 0.94 MiB binary does not bundle a TLS stack or `libc`.
- **Live mods run with your permissions.** Just like `~/.emacs` or shell scripts, `~/.ontrop/mods/` has full access to your environment. Use `--no-evolve` for read-only mode or `--safe` to boot without user mods.
- **Safety rails, not magic intelligence.** Trial tests and regressions catch broken edits; they do not prove unbounded self-improvement.
- **Snapshots freeze the VM and git tree, not the outside world.** External APIs, databases, and background processes cannot be rewound.
- **Live cells cover module-level `defn`, not `,expr`.** A function you define with `, (defn ...)` is an ordinary closure: it runs correctly, but wrapping it with `advice!` will not affect it, and `/rollback` has nothing to roll back. Module definitions — the ones mods and the harness itself load — are the ones with cells.
- **macOS release binaries are unsigned.** The `curl` installer clears the quarantine attribute automatically; Linux users can build from source in seconds via `sh tools/build.sh`.

---

## Name

**ontrop** — Greek *on* (`ὄν`, being / live state) + *tropos* (`τρόπος`, turn / reversible mode).
State itself is reversible.