# kernel/effects.janet -- Fiber effect runner (`yield [:effect tag payload]`).

(import ./core :as core)

(defn emit
  "Suspend the current Fiber until the harness handles `tag`."
  [tag payload]
  (yield [:effect tag payload]))

(defn- step [ctx fiber val opts]
  (def res (resume fiber val))
  (def st (fiber/status fiber))
  (cond
    (= st :dead) res
    (= st :error) (error res)
    (and (tuple? res) (= :effect (res 0)))
    (do
      (def tag (res 1))
      (def payload (res 2))
      (when-let [cb (and opts (opts :on-effect))]
        (cb ctx tag payload fiber))
      (def next-val (core/dispatch ctx tag payload))
      (step ctx fiber next-val opts))
    (error (string "unexpected fiber yield: " (string/format "%j" res)))))

(defn run-fiber
  "Run `fiber` to completion, dispatching yielded [:effect tag payload] through `ctx`."
  [ctx fiber &opt opts]
  (step ctx fiber (and opts (opts :initial)) opts))

(defn spawn [ctx thunk &opt opts]
  (run-fiber ctx (fiber/new thunk :p) opts))
