# ontrop

**An ~880 KB self-evolving coding agent written in Janet Lisp — possibly the smallest self-contained one around.**

> *Ordinary agents use tools to finish tasks. `ontrop` treats itself as rollbackable data.*


> Every sufficiently complicated TypeScript coding agent contains an ad-hoc,
> informally-specified, 200 MB reimplementation of half of Lisp.
>
> ontrop skips the middleman.



---

## Why `ontrop`?

Look at the current coding agent landscape:

- **Claude Code / OpenCode / Codex**: Powerful, ~200 MB+ runtimes, full-screen TUIs that hijack your terminal scrollback, selection, and `tmux` workflow.
- **Pi**: Brilliant minimalism — yet still carries Node/Bun, a separate QuickJS sandbox for codemode, and text-only JSONL session trees.
- **DeepSeek Harness (DSH)**: Pioneered the *no-privileged-kernel* self-evolving architecture — yet needs Cordis (IoC container), explicit effect cleanup, and a TypeScript build pipeline just to fake a live runtime.

In **Janet** (a modern, embeddable Lisp), all of that engineering scaffolding collapses into built-in language primitives:

| | Claude Code / OpenCode | Pi | DSH (Cordis) | **ontrop** |
| :--- | :--- | :--- | :--- | :--- |
| **Footprint** | ~200 MB+ runtime | ~150 MB (Node/Bun) | Node/TS + build chain | **~880 KB single binary** (~5.6k LOC)¹ |
| **Interface** | Full-screen TUI | Full-screen TUI | Web / CLI | **Live Streaming REPL** (zero terminal hijack) |
| **Codemode Sandbox** | External / container | Embedded QuickJS | External | **Native `make-env` capability domain** |
| **Plugin Kernel** | Built-in / hooks | Extensions | Cordis IoC container | **Plain prototype table + LIFO undo stack** |
| **Branching / Fork** | Chat history | JSONL text `/tree` | Event log | **Live Fiber `marshal` snapshots** |
| **Self-Evolution** | None | Manual extensions | Build + reload | **Homoiconic S-expr compile + replay gate** |

---

## Three Things Only a Lisp Agent Can Do

### 1. Time-travel the *running execution*, not just the chat log
Every other agent's `/fork` only splits message history. `ontrop`'s loop runs as a suspendable Fiber yielding algebraic effects. You can **`marshal` a suspended Fiber** — closures, lexical environment, harness state and all — then `unmarshal` it and resume with a *different* tool result.

You are not branching a transcript. You are branching live state. *(See `examples/time-travel.janet`)*

### 2. A Live REPL, not a glass-box TUI
Full-screen TUIs put the agent behind glass. `ontrop` puts you and the agent at the same Lisp operating table while keeping your native terminal scrollback, copy-paste, and `tmux` intact:

- **Plain text** — talk to the agent (or steer it mid-turn).
- **`/command`** — plugin-registered slash commands (`/snap`, `/rewind`, `/evolve`, `/lineage`, `/tree`).
- **`,expr`** — evaluate Janet **live inside the running harness**. Inspect state with `,(h/describe ctx)`, hot-patch a hook, and keep going.
- **`!cmd`** — run local shell commands directly.

### 3. Zero-build, evidence-gated self-evolution
Plugins are just S-expressions. There is no privileged kernel — unload the `core` plugin and the loop literally throws `unhandled effect`. When `ontrop` proposes a new tool or patch via `evolve`:

1. Compiles the S-expr inside a capability-restricted environment (no `os`/`file`/`net`/`ffi`).
2. Mounts it onto an isolated candidate harness.
3. Replays deterministic test scenarios against it.
4. Atomically commits to `lineage` and hot-swaps into the live session — or rolls back cleanly via LIFO undo thunks.

Real lineage output from an `ontrop` session that taught itself a `wordcount` tool:

```text
wordcount     7/7 scenarios passed   verdict=admitted   version=1
              hash=2664087f1530eb26
context-trim  7/7 scenarios passed   verdict=admitted   (intercepts :llm/complete;
              adds no tool, rewrites a harness policy)
```

---

## Quick Start

### Install (macOS)

```bash
curl -fsSL https://raw.githubusercontent.com/QiuYi111/ontrop/main/install.sh | sh
ontrop
```

The installer picks the right architecture, verifies the release `SHA256SUMS`,
installs into `~/.local/bin`, and adds it to your shell `PATH` if needed.

### Connect a model

The first interactive `ontrop` run asks once and writes
`~/.ontrop/config.janet` (mode 0600). You can also run it explicitly:

```bash
ontrop setup      # provider / model / base URL / API key wizard
ontrop config     # show the resolved endpoint (the key itself is never printed)
```

Prefer environment variables? Any of these work:

```bash
export OPENAI_API_KEY=sk-...            # OpenAI
export ANTHROPIC_API_KEY=...            # Anthropic
export DEEPSEEK_API_KEY=...             # DeepSeek (OpenAI-compatible)
export OPENROUTER_API_KEY=...           # OpenRouter

# local / self-hosted OpenAI-compatible endpoint (Ollama, vLLM, LM Studio…)
export OPENAI_BASE_URL=http://127.0.0.1:11434/v1
export ONTROP_MODEL=qwen2.5-coder

ontrop
```

| Provider | `:provider` | Env var | Default base URL |
| --- | --- | --- | --- |
| OpenAI | `:openai` | `OPENAI_API_KEY` | `https://api.openai.com/v1` |
| Anthropic | `:anthropic` | `ANTHROPIC_API_KEY` | `https://api.anthropic.com` |
| DeepSeek | `:openai` | `DEEPSEEK_API_KEY` | `https://api.deepseek.com/v1` |
| OpenRouter | `:openai` | `OPENROUTER_API_KEY` | `https://openrouter.ai/api/v1` |
| Ollama / local | `:openai` | *(none)* | `http://127.0.0.1:11434/v1` |
| Custom Anthropic-compatible | `:anthropic` | `ANTHROPIC_API_KEY` | your gateway URL |

Or write the file yourself:

```janet
@{:provider :openai
  :model "gpt-4.1-mini"
  :base-url "https://api.openai.com/v1"
  :api-key "sk-..."
  :context-budget 96000}
```

Precedence is **CLI flags > environment > `~/.ontrop/config.janet` > defaults**.
Reasoning effort is explicit: `ontrop --effort low|medium|high|max` (or set
`:effort` in the config / use `/effort` inside the REPL). Output caps default by
model family — DeepSeek on the OpenCode gateway gets 262,144 tokens rather than
the old 8k truncation. `ontrop config` prints both values.

No key is needed for `--provider mock` / `--provider echo` or the offline demos.

### Read-only and shared context

```bash
ontrop --no-evolve        # introspection on, self-modification off
```

`--no-evolve` leaves `core`, `commands` and `,expr` intact but does not mount the
evolution plugin, so `/evolve` and `/rollback` disappear. This is the safe seat
for demos, audits and enterprise use.

Shell commands are not a side channel: `!git diff` records its (truncated) output
as a user event in the shared session, so the next model turn already knows what
you just ran. Under `,expr` the tools are ordinary functions:
`, (read {:path "src/main.janet" :limit 20})`, `(grep {...})`, `(bash {...})`.
Those results are also appended to the shared session, so the agent sees the
same inspection you just did.

### Programmatic context (RLM) and harness diff

Inside the `eval` sandbox, `(sub-query "...")` is a tool-less, budget-capped
completion — enough to write Map-Reduce loops over long context in plain Janet.
`/diff-run <prompt>` runs the same prompt through a baseline harness (core only)
and the current harness and prints steps/tokens for both.

Paths follow XDG: config in `$XDG_CONFIG_HOME/ontrop`, data (sessions, snapshots,
lineage, history) in `$XDG_DATA_HOME/ontrop`, falling back to `~/.ontrop`.

### Sessions and resume

Every event is appended to a session log under
`$XDG_DATA_HOME/ontrop/sessions` (or `~/.ontrop/sessions` when XDG is unset):

```bash
ontrop --resume            # continue the most recent session
ontrop --resume <id|prefix|path>
ontrop sessions            # list sessions from the shell
/sessions                  # list them inside the REPL
```

`--session <file>` still opens an explicit log. Closing the terminal no longer
loses the thread — restart with `ontrop --resume` and the model sees the same
history.

### Build from source

No prebuilt artifact is checked in:

```bash
# requires janet + jpm (brew install janet) and a C compiler;
# the first build downloads Janet 1.43.1 and compiles a lean static libjanet
make build
# -> build/ontrop   (~880 KB)

./build/ontrop --version
```

Then try it completely offline:

```bash
# Run with the built-in mock provider
./build/ontrop --provider mock --script examples/mock-hello.janet -p "hi"

# Watch live execution-state branching (marshal/unmarshal suspended Fiber)
janet examples/time-travel.janet

# Watch evidence-gated self-evolution + rollback
janet examples/self-evolve.janet
```

`jpm build` also works for development, but links the system Janet and weighs ~1.04 MB.

Or launch the live streaming REPL with your own OpenAI/DeepSeek/Anthropic-compatible endpoint:

```bash
export OPENAI_API_KEY="sk-..."
./build/ontrop
```

Run modes: **Streaming REPL** (default) · **Print / Unix pipe (`-p`)** · **JSON-RPC** · **Janet SDK** · **Local Web Inspector**.

---

## Honest Boundaries

- **Capability isolation, not CPU isolation.** `eval` removes `os`/`file`/`net`/`ffi`, but a runaway loop can still burn CPU. Use `bash` timeouts for untrusted compute.
- **Admission is replay, not online learning.** Candidates are gated by fixed scenarios with a mock model. That proves "no deterministic regression", not "better with a real model".
- **The web console is localhost-only and unauthenticated.** Don't expose it with `--host 0.0.0.0`.
- **RLM is token-budgeted, not free.** `(sub-query ...)` draws from `:rlm-budget`
  (default 100k tokens); disable it with `:rlm false`.
- **Shell output enters context truncated.** `!cmd` records at most 4,000
  characters per call, so a noisy build log will not eat the context window.

¹ The ~880 KB figure excludes the OS-provided TLS stack: Janet has no TLS module, so HTTPS is delegated to a system `curl` child process. Comparisons with binaries that statically bundle TLS should say so.

## Name

**ontrop** = Greek *on* (ὄν, being / live state) + *tropos* (τρόπος, turn / reversible mode).
State itself is reversible.

## Architecture (For the Curious)

<details>
<summary>How Pi + DSH collapse into ~5,600 lines of Janet</summary>

| Concept | Pi / DSH Approach | `ontrop` Primitive | File |
| :--- | :--- | :--- | :--- |
| Zero-privilege kernel | Cordis IoC container | Prototype table (`table/setproto`) | `src/ontrop/harness.janet` |
| Temporal composability | `ctx.effect()` teardown | Per-registration LIFO undo thunks | `src/ontrop/harness.janet` |
| Spatial scoping | `ctx.inject` overrides | Prototype inheritance + `clone-harness` | `src/ontrop/harness.janet` |
| Steer & interruption | Step/Turn state machine | Resumable `yield` algebraic effects | `src/ontrop/effects.janet`, `src/ontrop/loop.janet` |
| Codemode sandbox | Embedded QuickJS | `eval` + `make-env` capability env | `src/ontrop/sandbox.janet` |
| Session tree | Append-only JSONL | S-expr event log + branch markers | `src/ontrop/session.janet` |

</details>
