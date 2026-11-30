# loop.janet -- the agent loop. It knows nothing but effect tags.
#
# There is no provider, no tool name, no file path and no terminal code in this
# file. Swap every plugin and this loop still means the same thing: build
# context, ask for a completion, execute tool calls, compact, repeat.

(import ./effects :as effects)
(import ./util :as u)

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
    # Steering is drained at effect boundaries: user messages typed while the
    # agent works become normal user turns, no thread is killed.
    (each s (effects/emit :steer/poll @{})
      (effects/emit :session/append {:type :user :content s :steer true}))
    (def built (effects/emit :ctx/build @{}))
    (def resp (effects/emit :llm/complete {:messages (built :messages)
                                           :tools (built :tools)}))
    (effects/emit :session/append
                  {:type :assistant
                   :content (or (resp :content) "")
                   :tool-calls (resp :tool-calls)
                   :usage (resp :usage)
                   :model (resp :model)
                   :stop-reason (resp :stop-reason)})
    (set final (or (resp :content) ""))
    (def calls (resp :tool-calls))
    (if (or (nil? calls) (empty? calls))
      (break)
      (each call calls
        (def out (effects/emit :tool/exec {:call call}))
        (effects/emit :session/append
                      {:type :tool
                       :call-id (call :id)
                       :name (call :name)
                       :content (out :content)
                       :is-error (out :is-error)})))
    (effects/emit :ctx/compact @{}))
  {:content final :steps step :stopped stopped})
