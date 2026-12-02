# mods/repl/live.janet -- Live Listener `,expr` with persistent native Janet env.
#
# Stores `:repl/live-env` in `(ctx :state)` and sets its prototype to `(env-for ctx)`
# on each evaluation so `(defn cow [] ...)` persists across `,expr` calls natively
# while still seeing newly mounted tools, defuns, and mods.

(import ../../kernel/core :as core)
(import ../../kernel/effects :as effects)
(import ../../kernel/snapshot :as snap)
(import ../../kernel/mods :as mods)
(import ../../kernel/sources :as sources)
(import ../../kernel/env :as env)
(import ../../kernel/util :as u)
(import ../core/session :as session)
(import ../core/evolve :as evolve)

(setdyn :ontrop/ns "live")

(defn- note-tool! [ctx name args result]
  (when-let [sess (ctx :session)]
    (def content
      (cond
        (table? result) (string (or (result :content) ""))
        (struct? result) (string (or (result :content) (string/format "%j" result)))
        (nil? result) ""
        (string result)))
    (def clipped (u/truncate (string/replace-all "\n" " " content) 2000))
    (when (not (empty? clipped))
      (session/append! sess :user
                       {:content (string "[tool] " name " "
                                         (u/one-line (string/format "%j" (or args @{})) 120)
                                         "\n" clipped)
                        :tool true}))))

(defn- tool-bindings [ctx]
  (def out @{})
  (each name (core/reg/keys ctx :tools)
    (when (and (not= "eval" name) (not= "source" name))
      (put out (symbol name)
           (fn [&opt args]
             (def a (if (or (table? args) (struct? args)) args @{}))
             (def r (core/dispatch ctx :tool/exec {:call {:name name :arguments a}}))
             (note-tool! ctx name a r)
             r))))
  (put out 'tool
       (fn [name &opt args]
         (def a (or args @{}))
         (def r (core/dispatch ctx :tool/exec {:call {:name (string name) :arguments a}}))
         (note-tool! ctx (string name) a r)
         r))
  out)

(defn env-for [ctx]
  (def extra (merge (core/fn-bindings)
                    @{'ctx ctx
                      'state (ctx :state)
                      'config (ctx :config)
                      'session (ctx :session)
                      'cwd (os/cwd)
                      'snap/take snap/take
                      'snap/load snap/load
                      'snap/resume snap/resume
                      'snap/list-snapshots snap/list-snapshots
                      'snap/describe snap/describe
                      'mods/list mods/list-mods
                      'mods/load! (fn [n &opt fp] (mods/load-mod! ctx n fp))
                      'mods/save! (fn [n src &opt opts] (mods/save-mod! ctx n src opts))
                      'mods/unload! mods/unload-mod!
                      'mods/disable! mods/disable-mod!
                      'mods/rollback! (fn [n] (mods/rollback-mod! ctx n))
                      'evolve/evaluate evolve/evaluate
                      'session/messages session/messages
                      'session/tree session/tree
                      'session/usage-totals session/usage-totals
                      'session/tool-calls session/tool-calls
                      'session/list-sessions session/list-sessions
                      'session/load-session session/load-session
                      'session/fork session/fork
                      'session/rewind session/rewind}
                    (tool-bindings ctx)))
  (env/make-live-env {:extra extra}))

(defn- describe-value [v]
  (if (string? v)
    v
    (do
      (def r (protect (string/format "%j" v)))
      (if (r 0) (r 1) (string (type v))))))

(def rent-scope
  "Scope that owns everything `,expr` and the `eval` tool register.
  `/eval-clear` disposes it, so a bad interceptor can be dropped without
  restarting ontrop. Rentals never touch disk, so a restart already clears them."
  :eval/rent)

(core/defun eval-code [ctx code]
  (sources/install-module-loader!)
  (def parsed (protect (parse-all code)))
  (if (not (parsed 0))
    {:ok false :error (string "parse error: " (parsed 1))}
    (with-dyns [:ontrop/scope rent-scope]
      (do
        (def live-env
          (or (u/get-in ctx [:state :repl/live-env])
              (let [t @{}] (put (ctx :state) :repl/live-env t) t)))
        (table/setproto live-env (env-for ctx))
        (var last-val nil)
        (var err-res nil)
        (each form (parsed 1)
          (when (nil? err-res)
            (def compiled (protect (compile form live-env)))
            (if (not (and (compiled 0) (function? (compiled 1))))
              (set err-res
                   {:ok false :error (string "compile error: "
                                             (let [err (compiled 1)]
                                               (if (and (table? err) (err :error))
                                                 (string (err :error) " (line " (err :line) ")")
                                                 err)))})
              (do
                (def r (protect ((compiled 1))))
                (if (r 0)
                  (set last-val (r 1))
                  (set err-res {:ok false :error (string (r 1))}))))))
        (or err-res {:ok true :value (describe-value last-val)})))))

(defn init! [ctx]
  (put (ctx :state) :repl/live-env @{})
  (core/on-dispose! (fn [] (put (ctx :state) :repl/live-env nil)))
  (core/handle ctx :live/eval
               (fn [payload _next c]
                 (eval-code c (payload :code))))
  nil)
