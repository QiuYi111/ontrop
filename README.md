![ontrop](images/ascii-art-text.png)

English | [简体中文](README.zh-CN.md)

A weekend toy that turned into my daily tool: **ontrop**, a sub-1 MiB self-modifying coding agent harness built in Janet Lisp (`0.95 MiB` single binary, with its own source tree packed inside).

Two years ago I was a big Emacs fan. I loved Org-mode and the absurd hackability, but Elisp's quirks and maintenance cost eventually wore me down and I moved to Vim. You know how the story goes next: coding agents showed up, even VS Code started feeling optional, and the old editor wars quietly ended.

One day, partly inspired by `pi` and `dsh`, I wondered what would happen if you built an agent harness in a modern Lisp. That became `ontrop`. It has a bit of that Emacs feel, stays in a normal terminal REPL, and starts fast enough (`6.2 ms`) that I now use it as my default shell instead of `zsh`.

<a href="https://cdn.jsdelivr.net/gh/QiuYi111/ontrop@main/demo.mp4"><img src="images/demo.gif" alt="ontrop demo: hot-adding /side mid-session, then /rewind undoing a bad rm -f" width="100%"></a>

<sub><b>0:11</b> hot-add a <code>/side</code> command mid-conversation, zero restart (and self-patch the tool-leak it introduced) · <b>0:41</b> <code>rm -f legacy.py</code> wrecks the tests, <code>/rewind</code> restores it · <a href="https://cdn.jsdelivr.net/gh/QiuYi111/ontrop@main/demo.mp4">full-quality MP4</a></sub>

## Install

```bash
# macOS (Homebrew)
brew install QiuYi111/tap/ontrop

# or npx
npx ontrop

# or install script
curl -fsSL https://raw.githubusercontent.com/QiuYi111/ontrop/main/install.sh | sh
```

*(Pick one install method so binaries on `PATH` do not shadow each other.)*

## What makes it a bit different

### 1. Embedded source, live-editable runtime

The entire `src/` directory is DEFLATE-compressed inside the 0.95 MiB binary and wired into Janet's `module/loaders`. Wherever you drop the executable, both you (`, (source "mods/core/agent-loop.janet")`) and the model can read the exact code currently running.

Module-level `defn`s compile into rebindable C cells (`OntropLiveFn`), so plugins and core internals (context assembly, `AGENTS.md` loading, `SKILL.md` routing) can be patched mid-session with zero restart. Capping noisy tool outputs on the fly takes 6 lines (`examples/candidates/context-trim.janet`):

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

Every change saves as a plain `.janet` file under `~/.ontrop/mods/`. There is an isolated trial runner (`:trial/mod`), though the model still manages to break things now and then. When it does, you can roll back one version (`/rollback <name>`), disable the mod (`/disable <name>`), or boot clean with `ontrop --safe`.

### 2. Execution-state snapshots and time travel (`/snap` & `/restore`)

Because the agent loop runs as a suspendable Janet Fiber, snapshots can freeze live execution state rather than only branching chat history.

`/snap [tag]` captures two things right before a tool call: the suspended Fiber stack (~126 KB headless, ~240 KB in REPL) and the current working tree via a temporary-index `git write-tree` (without touching your real `.git/index` or `HEAD`). That keeps the whole scene intact so local shell side effects can be rolled back too.

`/restore <name> [redirect...]` restores the workspace and resumes the Fiber without re-running earlier steps, letting you branch a different path in `/tree`. Since unmarshaled Fibers reconnect their live cells to the current process, you can patch a buggy function and `/restore` so subsequent calls use the new code. Pass `--auto-snap` to snapshot failed turns automatically (`examples/world-time-travel.janet`).

### 3. A native terminal REPL that doubles as a shell

`ontrop` stays in your normal terminal stream instead of taking over the full screen, so native scrollback, text selection, and `tmux` work as expected:

- **Plain text**: talk to the model, or steer it while tools are running.
- **`!cmd`**: run a shell command and keep its output in context.
- **`,expr`**: evaluate Janet directly inside the live process (inspect state, attach `advice!`, test a hook). Everything created via `,expr` lives in a disposable `:eval/rent` scope that `/eval-clear` drops cleanly without restarting.
- **`/command`**: slash commands (`/snap`, `/restore`, `/evolve`, `/rollback`, `/disable`, `/mods`, `/tree`).
- **`ontrop --shell`**: shell-first mode (`examples/shell-first.janet`), handy when you mostly want a normal shell and only call the agent occasionally.

## Measured (0.7.1, macOS arm64)

| Metric                                          | Value                                                   |
| :---------------------------------------------- | :------------------------------------------------------ |
| Single binary (with compressed `src/` inside) | **0.95 MiB** (`995,408 B`)                      |
| Cold start (`ontrop --version`, median of 30) | **6.2 ms**                                        |
| First REPL prompt (PTY, median of 5)            | **31.5 ms**                                       |
| Idle / peak REPL memory (RSS)                   | **6.8 MB** / **11.8 MB**                    |
| Live cell call vs plain `defn`                | **~21 ns** vs **~22 ns** *(within noise)* |

Reproduce offline (no API key needed): `python3 tools/bench.py`

## Under the hood (and why patch the VM instead of `:redef`?)

The kernel (`src/kernel/core.janet`) sits on four primitives: `scope`/`dispose!` for clean unloading, `OntropLiveFn` cells + `advice!`, `yield`-based effects, and embedded compressed sources.

```janet
(core/advice! 'config/resolve (fn [orig overrides] (merge (orig overrides) {:max-turns 40})))
(core/revert! 'config/resolve)
```

<details>
<summary><strong>Why a small VM patch instead of standard Janet <code>:redef</code>?</strong></summary>

Standard `:redef` handles direct top-level calls well, but three requirements in `ontrop` led to a small C abstract type (`OntropLiveFn`):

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
