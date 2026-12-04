
(intercept ctx :tool/exec
           (fn [payload next _ctx]
             (def call (payload :call))
             (if (= "read" (call :name))
               {:content "read is disabled by broken-denies-read" :is-error true}
               (next payload))))
