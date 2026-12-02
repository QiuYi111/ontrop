# main.janet -- thin Emacs-style live Janet boot entrypoint.

(import ./kernel/util :as u)
(import ./kernel/paths :as paths)
(import ./kernel/json :as json)
(import ./kernel/sources :as sources)
(import ./kernel/core :as core)
(import ./kernel/effects :as effects)
(import ./kernel/env :as env)
(import ./kernel/snapshot :as snap)
(import ./kernel/mods :as mods)
(import ./mods/core/config :as config)
(import ./mods/core/session :as session)
(import ./mods/core/sandbox :as sandbox)
(import ./mods/core/llm :as llm)
(import ./mods/providers/opencode :as provider-opencode)
(import ./mods/core/context :as context)
(import ./mods/core/instructions :as instructions)
(import ./mods/core/skills :as skills)
(import ./mods/core/tools :as tools)
(import ./mods/core/agent-loop :as agent-loop)
(import ./mods/core/auto-snap :as auto-snap)
(import ./mods/core/world-snap :as world-snap)
(import ./mods/core/evolve :as evolve)
(import ./mods/repl/live :as live)
(import ./mods/repl/driver :as tui-driver)
(import ./mods/repl/theme :as tui-theme)
(import ./mods/repl/picker :as tui-picker)
(import ./mods/repl/editor :as tui-editor)
(import ./mods/repl/prompt-line :as tui-prompt)
(import ./mods/repl/markdown :as tui-md)
(import ./mods/repl/completion :as tui-comp)
(import ./mods/repl/commands :as commands)
(import ./mods/repl/repl :as repl)
(import ./mods/frontends/setup :as fe-setup)
(import ./mods/frontends/print :as fe-print)
(import ./mods/frontends/cli :as fe-cli)
(import ./mods/frontends/jsonrpc :as fe-json)

(def VERSION "0.6.6")

(defn- register-kernel-modules! []
  (when (empty? sources/registered-modules)
    (sources/register-module! "kernel/core"
                              @{'scope @{:macro true :value core/scope}
                                'defun @{:macro true :value core/defun}
                                'dispose! @{:value core/dispose!}
                                'on-dispose! @{:value core/on-dispose!}
                                'active-scopes @{:value core/active-scopes}
                                'call @{:value core/call}
                                'register-fn! @{:value core/register-fn!}
                                'advice! @{:value core/advice!}
                                'revert! @{:value core/revert!}
                                'list-fns @{:value core/list-fns}
                                'fn-bindings @{:value core/fn-bindings}
                                'make-ctx @{:value core/make-ctx}
                                'clone-ctx @{:value core/clone-ctx}
                                'handle @{:value core/handle}
                                'intercept @{:value core/intercept}
                                'handled? @{:value core/handled?}
                                'dispatch @{:value core/dispatch}
                                'reg/add! @{:value core/reg/add!}
                                'reg/get @{:value core/reg/get}
                                'reg/list @{:value core/reg/list}
                                'reg/keys @{:value core/reg/keys}
                                'describe @{:value core/describe}})
    (sources/register-module! "kernel/effects"
                              @{'emit @{:value effects/emit}
                                'run-fiber @{:value effects/run-fiber}
                                'spawn @{:value effects/spawn}})
    (sources/register-module! "kernel/util"
                              @{'get-in @{:value u/get-in}
                                'one-line @{:value u/one-line}
                                'truncate @{:value u/truncate}
                                'uid @{:value u/uid}
                                'home @{:value u/home}
                                'expand-home @{:value u/expand-home}
                                'sh-quote @{:value u/sh-quote}
                                'ensure-dir @{:value u/ensure-dir}
                                'read-file @{:value u/read-file}
                                'write-file @{:value u/write-file}
                                'append-file @{:value u/append-file}
                                'ago @{:value u/ago}
                                'lines @{:value u/lines}
                                'keywordize @{:value u/keywordize}
                                'content-hash @{:value u/content-hash}
                                'token-estimate @{:value u/token-estimate}
                                'iso-time @{:value u/iso-time}
                                'format-bytes @{:value u/format-bytes}
                                'file-size @{:value u/file-size}
                                'paint @{:value u/paint}})
    (sources/register-module! "kernel/paths"
                              @{'config-home @{:value paths/config-home}
                                'data-home @{:value paths/data-home}
                                'config-file @{:value paths/config-file}
                                'mods-dir @{:value paths/mods-dir}
                                'init-file @{:value paths/init-file}
                                'sessions @{:value paths/sessions}
                                'snapshots @{:value paths/snapshots}
                                'history @{:value paths/history}
                                'skills @{:value paths/skills}
                                'instructions-file @{:value paths/instructions-file}})
    (sources/register-module! "kernel/json"
                              @{'encode @{:value json/encode}
                                'decode @{:value json/decode}
                                'decode-prefix @{:value json/decode-prefix}
                                'get-in @{:value json/get-in}
                                'null @{:value json/null}})
    (sources/register-module! "kernel/sources"
                              @{'list-files @{:value sources/list-files}
                                'list-assets @{:value sources/list-assets}
                                'read @{:value sources/read}
                                'find @{:value sources/find}})
    (sources/register-module! "kernel/env"
                              @{'make-live-env @{:value env/make-live-env}
                                'eval-source @{:value env/eval-source}})
    (sources/register-module! "kernel/snapshot"
                              @{'take @{:value snap/take}
                                'load @{:value snap/load}
                                'resume @{:value snap/resume}
                                'list-snapshots @{:value snap/list-snapshots}
                                'describe @{:value snap/describe}})
    (sources/register-module! "kernel/mods"
                              @{'mods-dir @{:value mods/mods-dir}
                                'init-file @{:value mods/init-file}
                                'mod-path @{:value mods/mod-path}
                                'load-mod! @{:value mods/load-mod!}
                                'save-mod! @{:value mods/save-mod!}
                                'unload-mod! @{:value mods/unload-mod!}
                                'disable-mod! @{:value mods/disable-mod!}
                                'rollback-mod! @{:value mods/rollback-mod!}
                                'list-mods @{:value mods/list-mods}
                                'boot-load! @{:value mods/boot-load!}}))
  (sources/install-module-loader!))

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

(defn profile-modules
  "Return ordered [scope-name init-fn] pairs for profile:
   :headless | :cli | :print | :json | :repl"
  [profile &opt opts]
  (def o (or opts @{}))
  (def base
    @[[:core/config config/init!]
      [:core/session session/init!]
      [:core/llm llm/init!]
      [:provider/opencode provider-opencode/init!]
      [:core/context context/init!]
      [:core/instructions instructions/init!]
      [:core/skills skills/init!]
      [:core/tools tools/init!]
      [:core/agent-loop agent-loop/init!]
      [:core/auto-snap auto-snap/init!]
      [:core/world-snap world-snap/init!]])
  (unless (o :no-evolve)
    (array/push base [:core/evolve evolve/init!]))
  (case profile
    :headless base
    :cli (array/concat base @[[:frontend/setup fe-setup/init!]
                             [:frontend/cli fe-cli/init!]])
    :print (array/concat base @[[:frontend/print fe-print/init!]])
    :json (array/concat base @[[:frontend/jsonrpc fe-json/init!]])
    :repl (array/concat base
                        @[[:frontend/setup fe-setup/init!]
                          [:repl/driver tui-driver/init!]
                          [:repl/theme tui-theme/init!]
                          [:repl/picker tui-picker/init!]
                          [:repl/editor tui-editor/init!]
                          [:repl/prompt-line tui-prompt/init!]
                          [:repl/markdown tui-md/init!]
                          [:repl/completion tui-comp/init!]
                          [:repl/live live/init!]
                          [:repl/commands commands/init!]
                          [:repl/repl repl/init!]])
    (error (string "unknown profile: " profile))))

(defn- resolve-session-file [o]
  (or (o :session)
      (when (o :resume)
        (def spec (if (= :latest (o :resume)) nil (o :resume)))
        (def p (session/resolve-session spec))
        (unless p (fail (string "no session found for --resume " (if (= :latest (o :resume)) "latest" (o :resume)))))
        p)))

(defn make-runtime
  "Build a live Janet ctx, initialize profile scopes, load :config & :session,
   and boot-load ~/.ontrop/init.janet + ~/.ontrop/mods/*.janet unless :safe."
  [o]
  (register-kernel-modules!)
  (when-let [cfg-path (o :config)]
    (setdyn :ontrop/config (u/expand-home cfg-path)))
  (when-let [cwd (u/get-in o [:overrides :cwd])]
    (os/cd (u/expand-home cwd)))

  (def profile
    (or (o :profile)
        (if (o :sub) :cli (or (o :mode) :repl))))

  # Clean any prior global scopes from an earlier make-runtime in the same process
  (each sk (core/active-scopes)
    (core/dispose! sk))

  (def ctx (core/make-ctx))
  (put ctx :state @{:steer @[] :cancelled false :mock-index 0
                    :started (os/time) :no-evolve (if (o :no-evolve) true false)
                    :active-procs @{}
                    :profile profile})

  (each [sk init-fn] (profile-modules profile o)
    (core/dispose! sk)
    (core/scope sk (init-fn ctx)))

  (def cfg (config/resolve (o :overrides)))
  (when (o :script)
    (put cfg :mock-script (load-script (o :script))))
  (put ctx :config cfg)

  (def sess-file (resolve-session-file o))
  (def sess
    (if sess-file
      (if (os/stat sess-file :mode)
        (session/load-session sess-file)
        (session/make-session {:file (u/expand-home sess-file)}))
      (session/make-session {:file (session/default-session-file cfg)})))
  (when (empty? (sess :events))
    (session/append! sess :meta {:key :cwd :value (os/cwd)})
    (session/append! sess :meta {:key :model :value (cfg :model)})
    (session/save-session sess))
  (put ctx :session sess)

  (mods/boot-load! ctx {:safe (o :safe)})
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
