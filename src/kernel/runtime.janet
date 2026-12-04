
(import ./util :as u)
(import ./paths :as paths)
(import ./json :as json)
(import ./sources :as sources)

(sources/install-module-loader!)

(import ./core :as core)
(import ./effects :as effects)
(import ./env :as env)
(import ./snapshot :as snap)
(import ./mods :as mods)
(import ../mods/core/config :as config)
(import ../mods/core/session :as session)
(import ../mods/core/sandbox :as sandbox)
(import ../mods/core/llm :as llm)
(import ../mods/providers/opencode :as provider-opencode)
(import ../mods/core/context :as context)
(import ../mods/core/instructions :as instructions)
(import ../mods/core/skills :as skills)
(import ../mods/core/tools :as tools)
(import ../mods/core/agent-loop :as agent-loop)
(import ../mods/core/auto-snap :as auto-snap)
(import ../mods/core/evolve :as evolve)

(def VERSION "0.7.3")

(defmacro- register-mods! [& pairs]
  (def env (curenv))
  (def forms @['do])
  (each [mod-name prefix] (partition 2 pairs)
    (def kv @[])
    (eachp [k v] env
      (when (and (symbol? k) (string/has-prefix? prefix (string k)) (table? v) (has-key? v :value))
        (def sym (symbol (string/slice (string k) (length prefix))))
        (array/push kv ~(quote ,sym))
        (array/push kv (if (v :macro) ~@{:macro true :value ,k} k))))
    (array/push forms ~(sources/register-module! ,mod-name (table ,;kv))))
  (tuple ;forms))

(defn- register-kernel-modules! []
  (when (empty? sources/registered-modules)
    (register-mods!
      "kernel/core" "core/"
      "kernel/effects" "effects/"
      "kernel/util" "u/"
      "kernel/paths" "paths/"
      "kernel/json" "json/"
      "kernel/sources" "sources/"
      "kernel/env" "env/"
      "kernel/snapshot" "snap/"
      "kernel/mods" "mods/"
      "mods/core/skills" "skills/"))
  (sources/install-module-loader!))

(defn portable-modules
  "The `[scope-name init-fn]` pairs every entry point shares.

  Ordered, and the order matters: `config` resolves the model and working
  directory that `session` and `llm` read; `tools` registers the tool table that
  `agent-loop` dispatches through."
  []
  @[[:core/config config/init!]
    [:core/session session/init!]
    [:core/llm llm/init!]
    [:provider/opencode provider-opencode/init!]
    [:core/context context/init!]
    [:core/instructions instructions/init!]
    [:core/skills skills/init!]
    [:core/tools tools/init!]
    [:core/agent-loop agent-loop/init!]
    [:core/auto-snap auto-snap/init!]])

(defn make-runtime
  "Build a live Janet ctx and initialize it.

  `o` keys:
    :profile        entry-point hint, stored on `(:state :profile)`
    :modules        extra `[scope-name init-fn]` pairs appended after the
                    portable set (this is how an entry point adds a frontend)
    :pre-modules    pairs inserted *before* the portable set, for capabilities
                    the portable modules need at their own init time (e.g. a
                    transport registration)
    :config :session :resume :script :safe :shell
                    see `main.janet`'s CLI decoder
    :overrides      config overrides passed to `config/resolve`

  Never imports, never touches a terminal. Everything host-specific arrives
  through `o`."
  [o]
  (def o (or o @{}))
  (core/rehydrate-live-fns!)
  (register-kernel-modules!)
  (when-let [cfg-path (o :config)]
    (setdyn :ontrop/config (u/expand-home cfg-path)))
  (when-let [cwd (u/get-in o [:overrides :cwd])]
    (u/cd (u/expand-home cwd)))

  (def profile (or (o :profile) :repl))

  (each sk (core/active-scopes)
    (core/dispose! sk))

  (def ctx (core/make-ctx))
  (put ctx :state @{:steer @[] :cancelled false :mock-index 0
                    :started (os/time) :no-evolve (if (o :no-evolve) true false)
                    :active-procs @{}
                    :profile profile})

  (def modules
    (array/concat @[]
                  (or (o :pre-modules) @[])
                  (portable-modules)
                  (or (o :modules) @[])))
  (unless (o :no-evolve)
    (array/push modules [:core/evolve evolve/init!]))

  (each [sk init-fn] modules
    (core/dispose! sk)
    (core/scope sk (init-fn ctx)))

  (def cfg (config/resolve (o :overrides)))
  (when (o :script)
    (put cfg :mock-script (o :script)))
  (put ctx :config cfg)

  (def sess-file (o :session-file))
  (def sess
    (if sess-file
      (if (u/stat sess-file :mode)
        (session/load-session sess-file)
        (session/make-session {:file (u/expand-home sess-file)}))
      (session/make-session {:file (session/default-session-file cfg)})))
  (when (empty? (sess :events))
    (session/append! sess :meta {:key :cwd :value (u/cwd)})
    (session/append! sess :meta {:key :model :value (cfg :model)})
    (session/save-session sess))
  (put ctx :session sess)

  (mods/boot-load! ctx {:safe (o :safe)})
  ctx)

(defn attach!
  "Initialize `[scope-name init-fn]` pairs on an existing ctx. Used by an entry
  point that needs to add a capability after `make-runtime` (a frontend, a tool)."
  [ctx modules]
  (each [sk init-fn] modules
    (core/dispose! sk)
    (core/scope sk (init-fn ctx)))
  ctx)
