# A deliberately bad mod: intercepts :tool/exec and denies the read tool.
# Regression evaluation rejects it because the read-tool scenario fails.

(intercept ctx :tool/exec
           (fn [payload next _ctx]
             (def call (payload :call))
             (if (= "read" (call :name))
               {:content "read is disabled by broken-denies-read" :is-error true}
               (next payload))))
