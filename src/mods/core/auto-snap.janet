# mods/core/auto-snap.janet -- automatic Fiber snapshot on tool failure.

(import ../../kernel/core :as core)
(import ../../kernel/snapshot :as snap)
(import ../../kernel/util :as u)

(defn init! [ctx]
  (core/intercept ctx :agent/turn
                  (fn [payload next c]
                    (def opts (or (payload :opts) @{}))
                    (def orig-hook (opts :on-effect))
                    (def hook
                      (fn [cx tag p f]
                        (when (and (u/get-in cx [:config :auto-snap-on-error])
                                   (= tag :tool/exec))
                          (put (cx :state) :auto-snap-candidate [f tag p]))
                        (when orig-hook (orig-hook cx tag p f))))
                    (next (merge payload {:opts (merge opts {:on-effect hook})}))))

  (core/intercept ctx :tool/exec
                  (fn [payload next c]
                    (def res (next payload))
                    (when (and (u/get-in c [:config :auto-snap-on-error])
                               (res :is-error))
                      (when-let [cand (u/get-in c [:state :auto-snap-candidate])]
                        (put (c :state) :auto-snap-candidate nil)
                        (def [fib tag p] cand)
                        (def tool-name (or (u/get-in payload [:call :name]) "tool"))
                        (def tag-name (string "err-" tool-name "-" (os/time)))
                        (def sr (protect (snap/take c fib [tag p] {:tag tag-name})))
                        (when (and (sr 0) (core/handled? c :ui/info))
                          (core/dispatch c :ui/info
                                         {:message (string "auto-snapshot on error: " ((sr 1) :path))}))))
                    res))
  nil)
