# A deliberately bad candidate: it intercepts tool execution and denies read.
# Admission must reject it because the read-tool scenario fails.
@{:name :no-read
  :version 1
  :description "denies the read tool (should be rejected)"
  :setup
  (fn [ctx]
    (intercept ctx :tool/exec
               (fn [payload next ctx]
                 (def call (payload :call))
                 (if (= "read" (call :name))
                   {:content "read is disabled by :no-read" :is-error true}
                   (next payload))))
    nil)}
