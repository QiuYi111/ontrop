# ontrop

**A 932 KB self-evolving coding agent written in Janet Lisp.**

> *Ordinary agents use tools to finish tasks. `ontrop` treats itself as rollbackable data.*

```text
> Every sufficiently complicated TypeScript coding agent contains an ad-hoc,
> informally-specified, 200 MB reimplementation of half of Lisp.
>
> ontrop skips the middleman.
```

[▶ Watch 20s Demo GIF here: Live `,expr` surgery · Fiber time-travel · Self-evolving a new tool]

---

## Why `ontrop`?

Look at the current coding agent landscape:

- **Claude Code / OpenCode / Codex**: Powerful, ~200 MB+ runtimes, full-screen TUIs that hijack your terminal scrollback, selection, and `tmux` workflow.
- **Pi**: Brilliant minimalism — yet still carries Node/Bun, a separate QuickJS sandbox for codemode, and text-only JSONL session trees.
- **DeepSeek Harness (DSH)**: Pioneered the *no-privileged-kernel* self-evolving architecture — yet needs Cordis (IoC container), explicit effect cleanup, and a TypeScript build pipeline just to fake a live runtime.

In **Janet** (a modern, embeddable Lisp), all of that engineering scaffolding collapses into built-in language primitives:

| | Claude Code / OpenCode | Pi | DSH (Cordis) | **ontrop** |
| :--- | :--- | :--- | :--- | :--- |
| **Footprint** | ~200 MB+ runtime | ~150 MB (Node/Bun) | Node/TS + build chain | **932 KB single binary** (~3.8k LOC) |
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
wordcount   7/7 scenarios passed   verdict=admitted   version=1
            hash=2664087f1530eb26
```

---

## Quick Start

Try it completely offline in 5 seconds:

```bash
# Run with the built-in mock provider
./build/ontrop --provider mock --script examples/mock-hello.janet -p "hi"

# Watch live execution-state branching (marshal/unmarshal suspended Fiber)
./build/ontrop --script examples/time-travel.janet

# Watch evidence-gated self-evolution + rollback
./build/ontrop --script examples/self-evolve.janet
```

Or launch the live streaming REPL with your own OpenAI/DeepSeek/Anthropic-compatible endpoint:

```bash
export OPENAI_API_KEY="sk-..."
./build/ontrop
```

Run modes: **Streaming REPL** (default) · **Print / Unix pipe (`-p`)** · **JSON-RPC** · **Janet SDK** · **Local Web Inspector**.

---

## Honest Boundaries

No hype, no hidden caveats:

- **Capability isolation, not CPU isolation**: `eval` strips `os`/`file`/`net`/`ffi` symbols, but a malicious loop can still burn CPU. Use `bash` with hard timeouts for untrusted compute.
- **Deterministic admission gate**: Self-evolution admission replays fixed scenarios with a mock model for millisecond determinism; real-LLM variance is tracked online post-admission.
- **Content hashing**: Uses a dual 32-bit polynomial hash (16 hex chars) for lineage addressing — not cryptographically collision-resistant.
- **Local Web UI**: Unauthenticated, bound strictly to `127.0.0.1`.

---

## Name

**ontrop** = Greek *on* (ὄν, being / live state) + *tropos* (τρόπος, turn / reversible mode).
State itself is reversible.

## Architecture (For the Curious)

<details>
<summary>How Pi + DSH collapse into ~3,800 lines of Janet</summary>

| Concept | Pi / DSH Approach | `ontrop` Primitive | File |
| :--- | :--- | :--- | :--- |
| Zero-privilege kernel | Cordis IoC container | Prototype table (`table/setproto`) | `harness.janet` |
| Temporal composability | `ctx.effect()` teardown | Per-registration LIFO undo thunks | `harness.janet` |
| Spatial scoping | `ctx.inject` overrides | Prototype inheritance + `clone-harness` | `harness.janet` |
| Steer & interruption | Step/Turn state machine | Resumable `yield` algebraic effects | `effects.janet`, `loop.janet` |
| Codemode sandbox | Embedded QuickJS | `eval` + `make-env` capability env | `sandbox.janet` |
| Session tree | Append-only JSONL | S-expr event log + branch markers | `session.janet` |

</details>
