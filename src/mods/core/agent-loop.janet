# plugins/core/agent-loop.janet -- the agent turn loop, as a hot-swappable plugin.

(import ../../kernel/effects :as effects)
(import ../../kernel/core :as core)
(import ../../kernel/util :as u)
(import ./session :as session)

(setdyn :ontrop/ns "agent")

(defn loop-fn [ctx input]
  (def max-steps (or (u/get-in ctx [:config :max-steps]) 64))
  (effects/emit :session/append {:type :user :content input})
  (var step 0)
  (var final "")
  (var stopped :end-turn)
  (while (< step max-steps)
    (++ step)
    (when (u/get-in ctx [:state :cancelled])
      (set stopped :cancelled)
      (break))
    (each s (effects/emit :steer/poll @{})
      (effects/emit :session/append {:type :user :content s :steer true}))
    (effects/emit :ctx/compact @{})
    (def built (effects/emit :ctx/build @{}))
    (def resp (effects/emit :llm/complete {:messages (built :messages)
                                           :tools (built :tools)}))
    (effects/emit :session/append
                  {:type :assistant
                   :content (or (resp :content) "")
                   :thinking (resp :thinking)
                   :thinking-signature (resp :thinking-signature)
                   :reasoning-content (resp :reasoning-content)
                   :tool-calls (resp :tool-calls)
                   :usage (resp :usage)
                   :model (resp :model)
                   :stop-reason (resp :stop-reason)})
    (set final (or (resp :content) ""))
    (def calls (resp :tool-calls))
    (if (or (nil? calls) (empty? calls))
      (break)
      (each call calls
        (when (u/get-in ctx [:state :cancelled])
          (set stopped :cancelled)
          (break))
        (def out (effects/emit :tool/exec {:call call}))
        (effects/emit :session/append
                      {:type :tool
                       :call-id (call :id)
                       :name (call :name)
                       :content (out :content)
                       :is-error (out :is-error)})))
    (when (= stopped :cancelled) (break))
    (when (>= step max-steps) (set stopped :max-steps)))
  {:content final :steps step :stopped stopped})

(defn- make-loop-fiber [ctx input]
  (fiber/new (fn []
               (try
                 (loop-fn ctx input)
                 ([e f]
                  (when (u/get-in ctx [:config :debug])
                    (print "error: " e)
                    (each fr (debug/stacktrace f 30) (print "   " fr)))
                  (error e))))))

(core/defun run-turn [ctx input &opt opts]
  (def opts (or opts @{}))
  (def st (ctx :state))
  (put st :cancelled false)
  (def sess (ctx :session))
  (when (and sess
             (not (empty? (string/trim (or input ""))))
             (nil? (session/title sess)))
    (session/set-title! sess
                        (string/trim (u/one-line (string input) 48))))
  (def fiber (make-loop-fiber ctx input))
  (put st :active-fiber fiber)
  (def user-hook (opts :on-effect))
  (def hook (fn [c tag payload f]
              (put st :pending-effect [tag payload])
              (when user-hook (user-hook c tag payload f))))
  (def result (effects/run-fiber ctx fiber (merge opts {:on-effect hook})))
  (when (core/handled? ctx :ui/end-stream)
    (core/dispatch ctx :ui/end-stream @{}))
  (put st :last-result result)
  result)

(defn init! [ctx]
  (core/handle ctx :steer/poll
               (fn [payload next ctx]
                 (def q (or (u/get-in ctx [:state :steer]) @[]))
                 (def out (array ;q))
                 (array/clear q)
                 out))
  (core/handle ctx :agent/turn
               (fn [payload next ctx]
                 (run-turn ctx (payload :input) (payload :opts))))
  nil)
