![ontrop](images/ascii-art-text.png)

```text
Every sufficiently complicated TypeScript coding agent contains an ad-hoc,
informally-specified, 200 MB reimplementation of half of Lisp.

ontrop skips the middleman.
```

A **0.95 MiB** single-binary coding agent built on a lightly patched Janet VM. Starts in **6 ms**, idles at **7 MB RAM**, modifies itself while running without restarting, and snapshots both VM state and `bash` file changes mid-turn.

<!-- TODO: 放一条 20 秒 MP4/GIF：前 10 秒运行中热改 agent 行为且不重启，后 10 秒 bash 删文件后一条 /restore 全还原 -->

I am not trying to out-feature Claude Code. Modern coding agent frameworks spend tens of thousands of lines rebuilding plugin hot-reload, lifecycle middleware, runtime hooks, and undo checkpoints on top of heavy runtimes. This repo is a working experiment in getting all of that natively out of four Lisp primitives in under 1 MiB.

## Install

```bash
# macOS (Homebrew)
brew install QiuYi111/tap/ontrop

# or npx
npx ontrop

# or install script
curl -fsSL https://raw.githubusercontent.com/QiuYi111/ontrop/main/install.sh | sh
```

*(Pick one method so binaries on `PATH` do not shadow each other.)*

## What drops out of a live Lisp runtime

| What heavy harnesses bolt on | How `ontrop` does it |
| :--- | :--- |
| Plugin API + rebuild/restart | Module-level `defn` compiles to a C live cell (`OntropLiveFn`). Swap or wrap functions with `advice!` at zero restart and negligible call overhead. |
| Middleware / hook chains | The loop runs as a suspendable Fiber yielding structured effects (`:llm/complete`, `:tool/exec`, `:ui/*`) that any mod can intercept. |
| Prompt-only `/rewind` (blind to `bash`) | `/snap` freezes the suspended Fiber (~126–240 KB) plus the working tree via a temp-index `git write-tree` (without touching `.git/index` or `HEAD`). |
| Guessing internals from external docs | The entire `src/` tree is DEFLATE-compressed inside the 0.95 MiB binary and mounted on `module/loaders`. Both you and the model read the exact running code. |

### 1. Patch the running agent in 6 lines

Context assembly, `AGENTS.md` loading, and `SKILL.md` routing are all live mods. Capping noisy tool outputs mid-session takes 6 lines (`examples/candidates/context-trim.janet`):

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

Changes save as plain `.janet` files under `~/.ontrop/mods/`, support scoped trial runs (`:trial/mod`), single-step rollback (`/rollback <name>`), unload (`/disable <name>`), or stock boot (`ontrop --safe`).

### 2. Rewind `bash` side effects and branch mid-turn

Prompt-level undo only reverts chat messages and built-in file edits; if the model runs `rm`, `mv`, or a bad script in `bash`, your workspace stays broken.

`/snap [tag]` captures both the suspended Fiber and the working directory right before a tool call. `/restore <name> [redirect...]` restores the workspace and resumes the Fiber without re-running earlier steps, letting you branch a different path in `/tree`. Because unmarshaled Fibers reconnect their live cells to the current process, you can patch a buggy function and `/restore` so subsequent calls from that turn hit the new code. Pass `--auto-snap` to freeze failed turns automatically (`examples/world-time-travel.janet`).

### 3. Plain terminal stream

`ontrop` writes directly to your terminal instead of taking over the screen, so native scrollback, text selection, and `tmux` work normally.

- **Plain text**: talk to the model, or steer it while tools are running.
- **`,expr`**: evaluate Janet inside the live process (inspect state, attach `advice!`, test a hook). Definitions go into a disposable `:eval/rent` scope that `/eval-clear` drops cleanly without restarting.
- **`!cmd`**: run a shell command and keep its output in context.
- **`/command`**: slash commands (`/snap`, `/restore`, `/evolve`, `/rollback`, `/disable`, `/mods`, `/tree`).
- **`ontrop --shell`**: optional shell-first mode (`examples/shell-first.janet`).

## Measured (0.7.1, macOS arm64)

| Metric | Value |
| :--- | :--- |
| Single binary (with compressed `src/` inside) | **0.95 MiB** (`995,408 B`) |
| Cold start (`ontrop --version`, median of 30) | **6.2 ms** |
| First REPL prompt (PTY, median of 5) | **31.5 ms** |
| Idle / peak REPL memory (RSS) | **6.8 MB** / **11.8 MB** |
| Live cell call vs plain `defn` | **~21 ns** vs **~22 ns** *(within noise)* |

Reproduce offline (no API key needed): `python3 tools/bench.py`

## Under the hood (and why patch the VM instead of `:redef`?)

The kernel (`src/kernel/core.janet`) is built on four primitives: `scope`/`dispose!` for surgical mod cleanup, `OntropLiveFn` cells + `advice!`, `yield`-based effects, and embedded compressed sources.

```janet
(core/advice! 'config/resolve (fn [orig overrides] (merge (orig overrides) {:max-turns 40})))
(core/revert! 'config/resolve)
```

<details>
<summary><strong>Why a small VM patch instead of standard Janet <code>:redef</code>?</strong></summary>

Standard `:redef` handles direct top-level calls well, but three requirements in `ontrop` pushed us to a small C abstract type (`OntropLiveFn`):

1. **First-class functions in tables/hooks**: `ontrop` stores functions heavily in tool tables (`{:read read-fn}`), hook lists, and callbacks. With `:redef`, evaluating `read-fn` unboxes the ref array immediately, so registries keep holding stale functions after a reload.
2. **Symbol-based Fiber snapshots across dynamic mods**: On `/restore`, we wanted unmarshaled Fibers to reconnect to live functions (including user mods loaded after boot) without maintaining a dynamic `rreg`/`reg` registry across snapshots. Marshalling `OntropLiveFn` purely by symbol name handles this directly.
3. **Preserving `yield` and tail calls**: Unwrapping the cell inside `JOP_CALL` and `JOP_TAILCALL` (instead of using a C `call` hook or closure wrapper) keeps `&opt`, `&named`, `& rest`, `yield`, and tail calls native without crossing a C stack boundary.

**Implementation notes:**
- **Self-recursion**: Module-level `defn` binds the name to an empty cell first, then publishes the compiled function into it, so recursive calls dispatch through the cell too.
- **Native boundary**: Bootstrap modules (`util`, `core`, `sources`), private `defn-`, and nested `defn` inside function bodies remain plain native functions.

</details>

## Try offline & build from source

```bash
# scripted mock run or offline REPL (no API key)
ontrop --provider mock --script examples/mock-hello.janet -p "hi"
ontrop --provider mock --no-setup --safe

# read-only mode (introspection stays on; self-modification disabled)
ontrop --no-evolve
```

```bash
# build from source (requires cc, python3, curl, tar; fetches & patches Janet 1.43.1)
sh tools/build.sh

# run E2E test suites
.build/janet-1.43.1/build/janet tests/run.janet
```

More offline demos (`effects-demo`, `world-time-travel`, `self-evolve`, `evolve-loop`) live in `examples/`.

## Honest boundaries

- **HTTPS delegates to system `curl`.** The 0.95 MiB binary does not bundle a TLS stack or `libc`.
- **Mods run with your permissions.** Just like `~/.emacs` or shell scripts, `~/.ontrop/mods/` has full access to your environment. Use `--no-evolve` or `--safe` to restrict it.
- **Snapshots freeze the VM and git tree, not external state.** External APIs, databases, and background processes cannot be rewound.
- **Restored Fibers switch to patched code on subsequent calls.** If a Fiber yielded inside a function frame, that active frame finishes with the old bytecode; subsequent dispatches through live cells use the new implementation.
- **Live cells cover module-level `defn`, not `,expr`.** Functions defined via `, (defn ...)` are ordinary closures (`advice!` and `/rollback` do not apply to them).
- **macOS release binaries are unsigned.** The install script clears quarantine automatically; on Linux, build from source via `sh tools/build.sh`.
