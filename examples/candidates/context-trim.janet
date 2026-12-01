# A harness-level candidate: it does not add a tool, it intercepts the LLM
# effect and caps tool results in the model context. This is the kind of
# policy change "self-evolving harness" has to cover.
@{:name :context-trim
  :version 1
  :description "caps tool results in the LLM context (effect interceptor, no new tool)"
  :setup
  (fn [ctx]
    (intercept ctx :llm/complete
               (fn [payload next ctx]
                 (def msgs
                   (map (fn [m]
                          (if (= :tool (m :role))
                            (merge m {:content (truncate (or (m :content) "") 500)})
                            m))
                        (payload :messages)))
                 (next (merge payload {:messages msgs}))))
    nil)}
