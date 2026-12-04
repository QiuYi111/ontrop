---
name: ontrop-evolve
description: Live Janet Lisp runtime guide for inspecting state, evolving user mods, live skill overrides, adding defun/advice/tools/commands, and rolling back safely. Use when extending or modifying ontrop itself.
---

# Live Self-Evolution (`ontrop`)

`ontrop` is a live Janet Lisp image with dynamic `scope`/`dispose!` cleanup, `~/.ontrop/mods/*.janet` persistence, and live skill overrides.

## 1. Inspect First
- `mods` tool or `(describe ctx)`: active scopes, saved mods, and live `defun`s (`core/list-fns`).
- `source {}` (no args) lists all embedded files (`kernel/...`, `mods/...`, `skills/...`); then `source {path: "mods/..."}` or `source {symbol: "..."}`.

## 2. Quick API Recipes (all auto-cleaned by `dispose!`)
- **Command (`/foo`)**: `(add-command! ctx {:name "foo" :aliases ["f"] :group "agent" :summary "..." :usage "/foo [arg]" :run (fn [ctx args] "out")})`
- **Tool**: `(add-tool! ctx {:name "t" :description "..." :parameters {:type "object" :properties {:x {:type "string"}} :required @["x"]} :fn (fn [args ctx] ...)})`
- **Live `,expr` function**: `(defun foo [x] ...)` — omit `(setdyn :ontrop/ns ...)` if the user wants bare `, (foo x)`; set `(setdyn :ontrop/ns "ns")` for `, (ns/foo x)`.
- **Advice & Effects**: `(advice! 'ns/fn (fn [orig & args] (orig ;args)))`, `(intercept ctx :tool/exec (fn [p next c] (next p)))`, `(handle ctx :my/eff (fn [p next c] ...))`.
- **Custom `,expr` shortcut**: `(intercept ctx :live/eval (fn [p next c] (if (= "fish" (string/trim (p :code))) {:ok true :value "..."} (next p))))`
- **Context & Skill evolution**: `(advice! 'skills/select ...)` or `(advice! 'instructions/select ...)` customizes prompt filtering/ranking live.
- **Live Skills (no rebuild needed)**: write/edit `~/.ontrop/skills/<name>/SKILL.md` (user) or `.ontrop/skills/<name>/SKILL.md` (project), or register via `(reg/add! ctx :skills {:name "..." :description "..." :body "..."})` in a mod. Overriding a built-in skill (`ontrop-evolve`, `ontrop-harness`) preserves its inlined static prompt status—no `embed.py` or binary rebuild required. (`source {path: "skills/..."}` reads the embedded snapshot; `skill {name: "..."}` reads the active override.)
- Standard `(import kernel/core :as core)` and `(import mods/repl/theme :as theme)` resolve to the live pre-loaded modules in standalone binaries too.

## 3. Evolve Modes (`evolve` tool)
- **Inline**: `evolve {:name "foo" :source "..." :test "..."}`
- **From file / after `edit`**: write `~/.ontrop/mods/foo.janet` (or `/tmp/foo.janet`), then call `evolve {:name "foo" :test "..."}` (reloads existing mod) or `evolve {:path "/tmp/foo.janet" :name "foo" :test "..."}`.
- **In-place patch**: `evolve {:name "foo" :old "..." :new "..." :test "..."}` patches `~/.ontrop/mods/foo.janet`. `evolve` only ever creates or iterates standalone user mods.
- **Built-in behaviour is never patched by `evolve`**: use `advice!` / `intercept` / a `defun` override in a user mod instead.
- **`:test` note**: runs in `:trial/mod` against public `ctx` registries and `defun`s (not private `defn-` locals).

## 4. `eval` Tool & Recovery
- `eval` tool and REPL `,expr` share `mods/*` (`mods/list`, `mods/load!`, `mods/save!`, `mods/rollback!`), `snap/*`, `source`/`sources`/`find-source`, and all mounted tools.
- Keep mutable state in `(ctx :state)` + `on-dispose!`; emit `:ui/*` effects instead of touching terminal state directly.
- Undo/recovery: `(revert! 'sym)`, `/disable <name>` (one-shot), `/rollback <name>` / `rollback` tool (1 version back), `ontrop disable <name>`, or `ontrop --safe` (`emacs -Q`).
- `/reload` and a restart both re-run a loaded mod; if a saved mod breaks startup, delete or `/disable` it.
