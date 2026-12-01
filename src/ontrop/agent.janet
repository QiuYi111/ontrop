# agent.janet -- the SDK: build a harness, mount plugins, run turns, steer,
# branch, snapshot. Everything here is also what the CLI uses.

(import ./util :as u)
(import ./harness :as h)
(import ./session :as session)
(import ./config :as config)
(import ./ui :as ui)
(import ./effects :as effects)
(import ./loop :as loop)
(import ./snapshot :as snapshot)
(import ./commands :as commands)
(import ../plugins/core :as core)
(import ../plugins/evolution :as evolution)
(import ../plugins/commands :as commands)

(defn default-session-file [cfg]
  (def dir (or (cfg :session-dir) (session/session-dir)))
  (u/ensure-dir dir)
  (string dir "/" (u/uid "s_") ".janetl"))

(defn make-agent [&opt opts]
  (def opts (or opts @{}))
  (def cfg (config/resolve (merge (or (opts :config) @{}) (or (opts :overrides) @{}))))
  (def ctx (h/make-harness))
  (put ctx :config cfg)
  (put ctx :ui (or (opts :ui) (ui/null-ui)))
  (put ctx :state @{:steer @[] :cancelled false :mock-index 0
                    :started (os/time)
                    :no-evolve (= false (opts :evolution))})
  (def sess
    (cond
      (opts :session) (opts :session)
      (opts :session-file)
      (if (os/stat (opts :session-file) :mode)
        (session/load-session (opts :session-file))
        (session/make-session {:file (u/expand-home (opts :session-file))}))
      (session/make-session {:file (default-session-file cfg)})))
  (put ctx :session sess)
  (when (nil? (sess :file))
    (put sess :file (default-session-file cfg)))
  (when (empty? (sess :events))
    (session/append! sess :meta {:key :cwd :value (os/cwd)})
    (session/append! sess :meta {:key :model :value (cfg :model)})
    (session/save-session sess))
  (h/mount ctx core/plugin)
  (unless (= false (opts :evolution))
    (h/mount ctx evolution/plugin))
  (unless (opts :commands)
    (h/mount ctx commands/plugin))
  (each p (or (opts :plugins) @[])
    (h/mount ctx p))
  (when (opts :mock-script)
    (put (ctx :config) :mock-script (opts :mock-script)))
  (when (opts :deny-tools)
    (put (ctx :config) :deny-tools (opts :deny-tools)))
  (def a @{:ctx ctx :session sess :config cfg :fiber nil :last nil})
  (put (ctx :state) :agent a)
  a)

(defn- make-loop-fiber
  "Create the turn fiber in its own scope. Keeping the closure small matters:
  a suspended fiber keeps its whole captured environment alive, and snapshot
  marshaling must not reach the caller's UI/HTTP handles through it."
  [ctx input]
  (fiber/new (fn []
               (try
                 (loop/loop-fn ctx input)
                 ([e f]
                  (when (u/get-in ctx [:config :debug])
                    (print "error: " e)
                    (each fr (debug/stacktrace f 30) (print "   " fr)))
                  (error e))))))

(defn run
  "Run one user turn. opts are passed to effects/run-fiber
  (:on-effect is the snapshot hook)."
  [agent input &opt opts]
  (def ctx (agent :ctx))
  (def st (ctx :state))
  (put st :cancelled false)
  (def sess (ctx :session))
  (when (and (not (empty? (string/trim (or input ""))))
             (nil? (session/title sess)))
    (session/set-title! sess (session/derive-title input)))
  (def fiber (make-loop-fiber ctx input))
  (put agent :fiber fiber)
  (def user-hook (u/get-in (or opts @{}) [:on-effect]))
  (def hook (fn [c tag payload f]
              (put agent :pending [tag payload])
              (when user-hook (user-hook c tag payload f))))
  (def result (effects/run-fiber ctx fiber
                                 (merge (or opts @{}) {:on-effect hook})))
  (when-let [ui-t (ctx :ui)] ((ui-t :end-stream)))
  (put agent :last result)
  result)

(defn steer [agent text]
  (def st ((agent :ctx) :state))
  (array/push (st :steer) text)
  text)

(defn cancel [agent]
  (put ((agent :ctx) :state) :cancelled true)
  true)

(defn tree [agent]
  (session/tree (agent :session)))

(defn history [agent]
  (session/messages (agent :session)))

(defn fork [agent &opt id tag]
  (session/fork (agent :session) id tag))

(defn rewind [agent id]
  (session/rewind (agent :session) id))

(defn snapshot!
  "Snapshot the live turn (requires that a turn is suspended; see the
  :on-effect hook in run)."
  [agent &opt tag]
  (def fiber (agent :fiber))
  (unless fiber (error "no turn has been started"))
  (snapshot/take (agent :ctx) fiber (or (agent :pending) @[:none nil]) {:tag tag}))

(defn restore!
  "Restore a snapshot file and resume it. opts: :value :on-effect :ui :branch"
  [agent path &opt opts]
  (def opts (or opts @{}))
  (def payload (snapshot/load path))
  (def rctx (payload :ctx))
  (when (empty? (or (rctx :commands) @{}))
    (commands/register-builtins! rctx))
  (def ctx (payload :ctx))
  (put agent :ctx ctx)
  (put agent :session (ctx :session))
  (put agent :fiber (payload :fiber))
  (snapshot/resume payload (merge {:ui ((agent :ctx) :ui)} opts)))

(defn describe [agent]
  (h/describe (agent :ctx)))
