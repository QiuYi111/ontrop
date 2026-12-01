# ontrop

**A sub-1 MB, live-hackable Janet Lisp agent harness with reversible runtime state.**

A single binary (~900 KB / 912,080 B for macOS arm64) plus the system `curl` for
HTTPS. The **binary** stays under 1 MB; release archives and the npm package also
carry `src/` (~350 KB uncompressed), so the downloadable packages are larger. No Node, no Bun, no QuickJS, no runtime build step. The embedded web
console is a single file; the REPL keeps your native terminal scrollback,
selection and `tmux`.

---

## Why `ontrop`?

This project is a respectful remix of two ideas: **Pi's minimalism** (a small
tool loop, a session tree, no ceremony) and **DeepSeek Harness's no-privileged-
kernel design** (everything is an effect; every capability is reversible).
The experiment is a single question:

> If the whole harness lives inside an embeddable Lisp (Janet), how much of the
> usual TypeScript/Node scaffolding collapses into language primitives?

Four things collapse:

- **A privileged kernel** becomes a plain prototype table plus LIFO undo thunks.
- **Codemode isolation** becomes `make-env`: the compiler itself enforces the
  capability set, no separate JS sandbox.
- **Execution branching** goes past Pi's JSONL conversation tree: a suspended
  Fiber (closures, stack, harness) can be `marshal`ed and resumed with a
  different tool result.
- **Live hot-patching** becomes S-expression evaluation with no build step and
  an atomic remount.

---

## Core Runtime Primitives

### 1. Execution-state branching

An agent turn is a Fiber yielding algebraic effects:

```text
agent Fiber ──yield [:effect tag payload]──▶ harness handler chain
      ▲                                          │
      └──────────── resume(result) ◀─────────────┘
```

Because the Fiber is parked at a `yield`, `snapshot/take` can freeze the live
continuation — not just the transcript — and `snapshot/resume` can inject a
different result. Two restores of one snapshot are two execution branches with
no shared mutable state. See `examples/time-travel.janet`.

### 2. Live REPL, zero terminal hijack

Natural language, `/command`, `,expr` and `!cmd` share one input surface in the
native terminal stream:

- plain text talks to the model (and steers it mid-turn);
- `/snap`, `/tree`, `/sessions`, `/effort` are plugin-registered commands;
- `, (read {:path "src/main.janet"})` calls a tool **without the model**;
- `!git diff` runs the shell and records its output in the shared session.

No alternate screen, no scrollback takeover. When a turn runs, the prompt is
the only transient line; output is written above it.

### 3. Zero-privilege micro-kernel

The harness is a table. Tools, effect handlers, commands and services are
registered by plugins and unwound LIFO on unmount. Overlapping registrations
restore the previous value, not `nil`. `remount` is atomic: if the new setup
throws, the old plugin is put back. Unmount `core` and the loop fails with
`unhandled effect` — there is no hidden privileged layer.

---

## A Substrate for Harness-Level RSI

`ontrop` does **not** claim to solve recursive self-improvement, and it does not
claim that an agent gets smarter the longer it runs. It separates **mechanism**
from **policy**.

**Mechanism (guaranteed by the kernel):**

- capability-scoped compilation (`make-env`) with no `os`/`file`/`net`/`ffi`;
- candidate harnesses cloned from a clean core, never the live one;
- counterfactual replay of suspended Fibers (including a snapshot taken at the
  moment a real task failed);
- atomic remount, LIFO rollback and a content-addressed lineage ledger.

**Policy (four replaceable effects):**

| Effect | Payload | Returns |
| --- | --- | --- |
| `:evolve/propose` | `{:plugin}` | candidate plugin |
| `:evolve/evaluate` | `{:plugin}` | `{:pass :passed :total :tokens :results}` |
| `:evolve/admit` | `{:plugin :evaluation}` | evidence `{:verdict :reasons ...}` |
| `:evolve/select` | `{:plugin :evidence}` | `:commit` or `:reject` |

The built-in handlers are a **reference smoke policy**: seven deterministic
mock scenarios plus any `:tests` the candidate declares. `wordcount` ships its
own assertion and passes 8/8; `examples/candidates/context-trim.janet` adds no
tool at all — it intercepts `:llm/complete` and rewrites the context policy,
which is what makes this harness-level rather than tool synthesis.

Replace a stage without touching the engine:

```janet
(def plugin
  @{:name :my-policy
    :setup
    (fn [ctx]
      (intercept ctx :evolve/select
        (fn [payload next ctx]
          (def ev (payload :evidence))
          (def pass (get-in ev [:eval :pass]))
          (def cheap (< (get-in ev [:eval :tokens] 999999) 5000))
          (if (and pass cheap) :commit :reject)))
      nil)})
```

There is no claim here that this policy finds better agents; that is the
researcher's part. The substrate makes the experiment auditable.

---

## Quick Start

### Build

```bash
# requirements: janet + jpm, a C compiler, curl/tar for the first build
make build
# first run downloads Janet 1.43.1 and builds a lean static libjanet
# -> build/ontrop (~900 KB)
```

`jpm build` is the development path and links the system Janet (~1.04 MB).

### Offline, no key

```bash
./build/ontrop --provider mock --script examples/mock-hello.janet -p "hi"

printf ', (+ 40 2)\n/quit\n' | ./build/ontrop --provider mock --no-color
# => 42

./build/ontrop --web          # embedded web console on 127.0.0.1:7788
janet examples/self-evolve.janet
janet examples/time-travel.janet
```

### A real model

```bash
ontrop setup          # wizard: provider/model/base URL/key/effort
ontrop config         # resolved endpoint; the key is never printed
ontrop --effort high  # off | low | medium | high | max
```

Or export `OPENAI_API_KEY` / `ANTHROPIC_API_KEY` / `DEEPSEEK_API_KEY` /
`OPENROUTER_API_KEY`; `OPENAI_BASE_URL` points at Ollama, vLLM or any
OpenAI-compatible gateway.

If a gateway is flaky over IPv6 or a local proxy interferes, force the
transport:

```bash
ontrop --ipv4 -p "hello"
ontrop --no-proxy -p "hello"
``` DeepSeek on the OpenCode gateway defaults to a
262,144-token output cap and `output_config.effort`.

### Sessions and resume

Every event is appended to a session log. Closing the terminal no longer loses
the thread:

```bash
ontrop --resume              # latest session
ontrop --resume <id|title|prefix|path>
ontrop sessions              # from the shell
```

Inside the REPL:

```text
/sessions                    # titles, ids, age, event counts
/resume                      # open the ↑/↓ session picker
/resume <id|title|path>      # switch directly
/rename <title>              # rename the current session
```

Sessions are titled automatically from the first user prompt (for example
`fix the login redirect`), so `/sessions` and `ontrop sessions` are readable
without remembering `s_...` ids.

### Install (macOS release)

Homebrew (binary served through jsDelivr):

```bash
brew install QiuYi111/tap/ontrop
```

Or the one-liner (jsDelivr first, GitHub Releases as fallback):

```bash
curl -fsSL https://raw.githubusercontent.com/QiuYi111/ontrop/main/install.sh | sh
ontrop
```

Force a mirror with `--mirror github` or `--mirror jsdelivr`.

npm (both macOS binaries are inside the package):

```bash
npm install -g ontrop
# or run without installing
npx ontrop

# China mirror
npm install -g ontrop --registry=https://registry.npmmirror.com
```

Use **one** install method. The curl installer writes to `~/.local/bin`, which
usually comes before `/opt/homebrew/bin` in `PATH`; if you later install via
Homebrew, remove `~/.local/bin/ontrop` (or `hash -r` in the current shell) so the
Homebrew binary is the one that runs.

### Source access

The release ships `src/` and `examples/` with the binary (Homebrew:
`share/ontrop/src`, npm: `$ONTROP_SOURCE_DIR`, installer:
`~/.local/share/ontrop/src`). The model gets a `source` tool; from the REPL:

```text
, (sources)                              # list installed source files
, (source "src/ontrop/loop.janet")       # read a real file
, (find-source "add-tool")               # locate definitions
```

This is the actual code packaged with the build, so self-evolution can read the
harness API instead of guessing.

### Read-only mode

```bash
ontrop --no-evolve
```

Introspection (`/plugins`, `/tree`, `/sessions`, `,expr`) stays; the evolution
plugin, `/evolve`, `/rollback` and the web evolve endpoints are not mounted.

---

## Architecture

| Concept | Primitive | Path |
| --- | --- | --- |
| Harness, plugin lifecycle, LIFO undo, atomic remount | prototype table | `src/ontrop/harness.janet` |
| Algebraic effects, Fiber scheduler | `yield` + `resume` | `src/ontrop/effects.janet` |
| Agent loop (only knows effect tags) | ~50 lines | `src/ontrop/loop.janet` |
| Session tree, resume, usage | S-expression event log | `src/ontrop/session.janet` |
| Context assembly, compaction | token budget + summary | `src/ontrop/context.janet` |
| OpenAI/Anthropic streaming | SSE over `curl` | `src/ontrop/llm.janet` |
| Tools | read/write/edit/bash/grep/eval | `src/ontrop/tools.janet` |
| Capability sandbox | `make-env` + `compile` | `src/ontrop/sandbox.janet` |
| Live execution snapshots | `marshal`/`unmarshal` Fiber | `src/ontrop/snapshot.janet` |
| RSI mechanism, lineage | propose/evaluate/admit/select | `src/ontrop/evolve.janet` |
| Streaming REPL | raw `stty` + `/bin/cat` byte pump | `src/ontrop/repl.janet` |
| Terminal, line editing | UTF-8 width, history, menu | `src/ontrop/term.janet`, `src/ontrop/line.janet` |
| XDG paths | config/data dirs | `src/ontrop/paths.janet` |

### Measured (macOS 26 arm64, 0.3.3, mock provider)

| Metric | Value |
| --- | --- |
| `ontrop --version` cold start (median of 30) | **~6 ms** |
| first REPL prompt (pty, median of 5) | **~42 ms** |
| idle REPL RSS | **5.4 MB** |
| one mock turn peak RSS | **5.7 MB** |
| arm64 binary | **895,568 B** |

`python3 tools/bench.py` reproduces these; no network or API key involved.

The release binary statically links a lean `libjanet.a` (no core docstrings or
source maps, `-Os`) and dynamically links only `libSystem` / libc. Tests:
`janet tests/run.janet` (18 suites). CI runs the build, the suite and a
`/tmp`-detached binary smoke test on macOS and Linux.

---

## Honest Boundaries

1. **Transport and footprint.** There is no TLS stack inside the binary; HTTPS
   is delegated to a system `curl` child process. The sub-1 MB figure excludes
   the OS TLS stack and libc. Comparisons with binaries that statically bundle
   TLS should say so.
2. **Capability isolation, not resource isolation.** `make-env` removes
   `os`/`file`/`net`/`ffi`; it does not stop a CPU loop or bound memory. Use
   `bash` with timeouts for untrusted compute.
3. **Mechanism is not proven intelligence.** The seven mock scenarios and
   candidate `:tests` are a regression gate and smoke policy, not evidence of
   long-term improvement with a real model. Online evaluation and lineage
   pruning belong to policy plugins.
4. **VM state is not the external world.** A Fiber snapshot freezes the Janet
   stack, closures and harness; it does not snapshot the filesystem, a
   database, a git worktree or child processes.
5. **Current scope.** Cross-process `--resume` is supported and tested. The web
   console binds `127.0.0.1` only and has no authentication. Release builds
   strip core docstrings/source maps (`(doc map)` is unavailable); project
   functions keep theirs. macOS release assets are unsigned; the installer
   removes the quarantine attribute.

---

## Name

**ontrop** = Greek *on* (ὄν, being / live state) + *tropos* (τρόπος, turn /
reversible mode). State itself is reversible.
