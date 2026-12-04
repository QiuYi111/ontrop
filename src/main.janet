
(import ./kernel/runtime :as rt)

(import ./kernel/util :as u)
(import ./kernel/sources :as sources)
(import ./kernel/core :as core)
(import ./kernel/host-posix :as host-posix)
(import ./kernel/env :as env)
(import ./kernel/mods :as mods)

(host-posix/install!)

(import ./mods/core/session :as session)
(import ./mods/core/llm :as llm)
(import ./mods/core/transport-curl :as transport-curl)
(import ./mods/core/tools :as tools)
(import ./mods/core/tool-bash :as tool-bash)
(import ./mods/core/world-snap :as world-snap)
(import ./mods/repl/live :as live)
(import ./mods/repl/driver :as tui-driver)
(import ./mods/repl/theme :as tui-theme)
(import ./mods/repl/picker :as tui-picker)
(import ./mods/repl/editor :as tui-editor)
(import ./mods/repl/paste :as tui-paste)
(import ./mods/repl/prompt-line :as tui-prompt)
(import ./mods/repl/markdown :as tui-md)
(import ./mods/repl/completion :as tui-comp)
(import ./mods/repl/commands :as commands)
(import ./mods/repl/repl :as repl)
(import ./mods/frontends/headless :as fe-headless)
(import ./mods/frontends/setup :as fe-setup)
(import ./mods/frontends/print :as fe-print)
(import ./mods/frontends/cli :as fe-cli)
(import ./mods/frontends/jsonrpc :as fe-json)

(def VERSION rt/VERSION)

(def usage-text
  (string/join
   @[(string "ontrop " VERSION " -- live Janet Lisp agent with scope/dispose! and Fiber time-travel")
     ""
     "usage: ontrop [options] [prompt]"
     ""
     "modes"
     "  -p, --print <prompt>   one-shot, stream to stdout"
     "  -r, --repl             interactive REPL (default)"
     "      --json             newline-delimited JSON-RPC on stdio"
     ""
     "model"
     "      --provider <name>  openai | anthropic | mock | echo"
     "      --model <name>"
     "      --base-url <url>"
     "      --api-key <key>"
     "      --effort <level>   off | low | medium | high | max"
     "      --context-budget <n>"
     "      --ipv4             force curl IPv4"
     "      --no-proxy         bypass HTTP(S) proxies"
     "      --script <file>    mock provider response script"
     ""
     "agent & mods"
     "      --config <file>    default ~/.ontrop/config.janet"
     "      --session <file>   resume a session log"
     "      --resume [id]      continue latest session (or id/title/path)"
     "      --cwd <dir>"
     "      --max-steps <n>"
     "      --auto-snap        auto-snapshot on turn/tool errors"
     "      --shell            start REPL in shell-first (AI Eshell) mode"
     "      --safe             skip ~/.ontrop/init.janet and mods/*.janet (emacs -Q)"
     "      --no-evolve        read-only: disable evolve/rollback tools"
     "      --profile <name>   headless | print | json | cli | repl"
     "      --no-color"
     "      --no-setup"
     "      --verbose"
     ""
     "subcommands"
     "  ontrop sessions | tree <file> | snapshots | mods | evolve <file>"
     "  ontrop rollback <name> | disable <name> | sandbox-exec <file>"
     "  ontrop setup | config | version | help"]
   "\n"))

(defn- fail [msg &opt code]
  (file/write stderr (string "ontrop: " msg "\n"))
  (file/flush stderr)
  (os/exit (or code 2)))

(defn parse-args [argv]
  (def o @{:mode :repl :prompt nil :overrides @{} :sub nil :sub-args @[]})
  (var i 0)
  (while (< i (length argv))
    (def a (argv i))
    (defn next-arg [] (++ i) (def v (get argv i)) (unless v (fail (string a " needs a value"))) v)
    (cond
      (or (= a "-h") (= a "--help")) (do (print usage-text) (os/exit 0))
      (or (= a "-v") (= a "--version")) (do (print (string "ontrop " VERSION)) (os/exit 0))
      (or (= a "-p") (= a "--print")) (do (put o :mode :print) (put o :prompt (next-arg)))
      (or (= a "-r") (= a "--repl")) (put o :mode :repl)
      (= a "--json") (put o :mode :json)
      (= a "--provider") (put (o :overrides) :provider (keyword (next-arg)))
      (= a "--model") (put (o :overrides) :model (next-arg))
      (= a "--base-url") (put (o :overrides) :base-url (next-arg))
      (= a "--api-key") (put (o :overrides) :api-key (next-arg))
      (= a "--effort") (put (o :overrides) :effort (keyword (next-arg)))
      (= a "--context-budget") (put (o :overrides) :context-budget (scan-number (next-arg)))
      (= a "--ipv4") (put (o :overrides) :ipv4 true)
      (= a "--no-proxy") (put (o :overrides) :no-proxy true)
      (= a "--auto-snap") (put (o :overrides) :auto-snap-on-error true)
      (= a "--shell") (put o :shell true)
      (= a "--resume")
      (do
        (def nxt (get argv (inc i)))
        (if (and nxt (not (string/has-prefix? "-" nxt)))
          (do (put o :resume nxt) (++ i))
          (put o :resume :latest)))
      (= a "--script") (put o :script (next-arg))
      (= a "--config") (put o :config (next-arg))
      (= a "--session") (put o :session (next-arg))
      (= a "--cwd") (put (o :overrides) :cwd (next-arg))
      (= a "--max-steps") (put (o :overrides) :max-steps (scan-number (next-arg)))
      (= a "--no-color") (put (o :overrides) :color false)
      (= a "--color") (put (o :overrides) :color true)
      (= a "--no-setup") (put o :no-setup true)
      (= a "--no-evolve") (put o :no-evolve true)
      (or (= a "--safe") (= a "--no-lineage")) (put o :safe true)
      (= a "--profile") (put o :profile (keyword (next-arg)))
      (= a "--verbose") (put (o :overrides) :verbose true)
      (= a "--")
      (do (++ i)
          (while (< i (length argv))
            (array/push (o :sub-args) (argv i))
            (++ i)))
      (string/has-prefix? "-" a) (fail (string "unknown option " a))
      (nil? (o :sub))
      (do
        (put o :sub a)
        (++ i)
        (while (< i (length argv))
          (array/push (o :sub-args) (argv i))
          (++ i)))
      (do (put o :prompt a) (put o :mode :print)))
    (++ i))
  o)

(defn- load-script [path]
  (def text (u/read-file path))
  (unless text (fail (string "no such script " path)))
  (def parsed (protect (parse text)))
  (unless (parsed 0) (fail (string "cannot parse script: " (parsed 1))))
  (unless (array? (parsed 1)) (fail "mock script must be an array of responses"))
  (parsed 1))

(defn frontend-modules
  "The desktop half: frontends and terminal modules, chosen by `profile`.

  Kernel capabilities that own processes (`bash`, `world-snap`, `:curl`) are
  included here rather than in `kernel/runtime.janet`, so an embedded build never
  compiles them."
  [profile]
  (case profile
    :headless @[[:frontend/headless fe-headless/init!]]
    :cli @[[:frontend/setup fe-setup/init!]
           [:frontend/cli fe-cli/init!]]
    :print @[[:frontend/print fe-print/init!]]
    :json @[[:frontend/jsonrpc fe-json/init!]]
    :repl @[[:frontend/setup fe-setup/init!]
            [:repl/driver tui-driver/init!]
            [:repl/theme tui-theme/init!]
            [:repl/picker tui-picker/init!]
            [:repl/editor tui-editor/init!]
            [:repl/paste tui-paste/init!]
            [:repl/prompt-line tui-prompt/init!]
            [:repl/markdown tui-md/init!]
            [:repl/completion tui-comp/init!]
            [:repl/live live/init!]
            [:repl/commands commands/init!]
            [:repl/repl repl/init!]]
    (error (string "unknown profile: " profile))))

(defn host-modules
  "Capabilities this desktop binary provides and `kernel/runtime.janet` does not.

  `:core/tools` is wrapped rather than listed twice so the tool table keeps its
  single owner in `mods/core/tools.janet` and the `bash` tool stays opt-in."
  []
  @[[:core/tools (fn [ctx] (tools/init! ctx) (tool-bash/install! ctx))]
    [:core/world-snap world-snap/init!]])

(defn- resolve-session-file [o]
  (or (o :session)
      (when (o :resume)
        (def spec (if (= :latest (o :resume)) nil (o :resume)))
        (def p (session/resolve-session spec))
        (unless p (fail (string "no session found for --resume " (if (= :latest (o :resume)) "latest" (o :resume)))))
        p)))

(defn make-runtime
  "Desktop runtime: `kernel/runtime.janet` plus this binary's host capabilities.

  Kept at its original call signature and behaviour so every existing caller and
  test is unaffected."
  [o]
  (def o (or o @{}))
  (def profile
    (or (o :profile)
        (if (o :sub) :cli (or (o :mode) :repl))))
  (def ro (merge o {:profile profile
                    :pre-modules @[[:core/transport-curl transport-curl/install!]]
                    :modules (array/concat @[]
                                           (host-modules)
                                           (frontend-modules profile))
                    :session-file (resolve-session-file o)}))
  (when (o :script)
    (put ro :script (load-script (o :script))))
  (def ctx (rt/make-runtime ro))
  (when (and (= profile :repl) (o :shell))
    (core/dispose! :mod/shell-first)
    (core/scope :mod/shell-first
      (env/eval-source (sources/read "mods/optional/shell-first.janet")
                       {:current-file "mods/optional/shell-first.janet"
                        :extra {'ctx ctx}})))
  ctx)

(defn main [& args]
  (u/seed-rng!)
  (def cf (dyn :current-file))
  (def raw (if (or (empty? args) (nil? (first args)))
             (or (dyn :args) @[])
             args))
  (def argv
    (if (and (> (length raw) 0)
             (string? (raw 0))
             (or (= (raw 0) cf)
                 (= (raw 0) (dyn :executable))
                 (and (string/has-suffix? ".janet" (raw 0))
                      (os/stat (raw 0) :mode))))
      (slice raw 1)
      raw))
  (def o (parse-args argv))
  (case (o :sub)
    "version" (print (string "ontrop " VERSION))
    "help" (print usage-text)
    (do
      (def ctx (make-runtime o))
      (core/dispatch ctx :app/start {:opts o :version VERSION}))))
