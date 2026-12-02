# evolve-loop.janet -- live intercept on :agent/turn inside a disposable scope.

(import ../src/main :as app)
(import ../src/kernel/core :as core)

(def sess-dir (string "/tmp/ontrop-demo-loop-sess-" (os/time)))
(setdyn :ontrop/session-dir sess-dir)

(def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock} :safe true}))

(core/scope :demo/step-logger
  (core/intercept ctx :agent/turn
                  (fn [payload next _]
                    (merge (next payload) {:evolved-loop true}))))

(put (ctx :config) :mock-script @[{:content "hi"}])
(def turn (core/dispatch ctx :agent/turn {:input "hello"}))
(print "turn result :evolved-loop = " (turn :evolved-loop))

(core/dispose! :demo/step-logger)
(put (ctx :state) :mock-index 0)
(put (ctx :config) :mock-script @[{:content "hi again"}])
(def turn2 (core/dispatch ctx :agent/turn {:input "hello"}))
(print "after dispose! :evolved-loop = " (turn2 :evolved-loop))
(protect (os/execute ["/bin/rm" "-rf" sess-dir] :p))
