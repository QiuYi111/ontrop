# A harness-level mod: intercepts :llm/complete and caps tool results in context.
# Demonstrates changing agent policy without touching the core loop or adding tools.

(intercept ctx :llm/complete
           (fn [payload next _ctx]
             (def msgs
               (map (fn [m]
                      (if (= :tool (m :role))
                        (merge m {:content (truncate (or (m :content) "") 500)})
                        m))
                    (payload :messages)))
             (next (merge payload {:messages msgs}))))
