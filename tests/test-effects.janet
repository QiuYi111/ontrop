(import ./harness :as t)
(import ../src/ontrop/effects :as e)
(import ../src/ontrop/harness :as h)

(t/test "emit/run-fiber round trip"
  (fn []
    (def ctx (h/make-harness))
    (h/handle ctx :double (fn [p next c] (* 2 p)))
    (def f (fiber/new (fn [] (+ 1 (e/emit :double 20)))))
    (t/eq 41 (e/run-fiber ctx f))))

(t/test "effects flow in order and fiber state survives"
  (fn []
    (def ctx (h/make-harness))
    (def seen @[])
    (h/handle ctx :step (fn [p next c] (array/push seen p) (length seen)))
    (def f (fiber/new (fn []
                        (def a (e/emit :step :one))
                        (def b (e/emit :step :two))
                        [a b])))
    (t/eq @[1 2] (array ;(e/run-fiber ctx f)))
    (t/eq @[:one :two] seen)))

(t/test "unhandled effect raises"
  (fn []
    (def ctx (h/make-harness))
    (def f (fiber/new (fn [] (e/emit :nope 1))))
    (t/raises (fn [] (e/run-fiber ctx f)) "unhandled effect")))

(t/test "handler errors propagate with context"
  (fn []
    (def ctx (h/make-harness))
    (h/handle ctx :boom (fn [p next c] (error "kaboom")))
    (def f (fiber/new (fn [] (e/emit :boom nil))))
    (t/raises (fn [] (e/run-fiber ctx f)) "kaboom")))

(t/test "effect budget stops runaway loops"
  (fn []
    (def ctx (h/make-harness))
    (h/handle ctx :tick (fn [p next c] p))
    (def f (fiber/new (fn [] (var i 0) (while true (++ i) (e/emit :tick i)))))
    (t/raises (fn [] (e/run-fiber ctx f 50)) "budget")))

(t/test "restored fiber resumes with a supplied value"
  (fn []
    (def ctx (h/make-harness))
    (h/handle ctx :ask (fn [p next c] :original))
    (def f (fiber/new (fn [] (string "answer=" (e/emit :ask nil)))))
    (def v1 (resume f))
    (t/eq :ask (v1 1))
    (h/intercept ctx :ask (fn [p next c] :replaced))
    (t/eq "answer=injected" (e/run-fiber ctx f {:initial :injected}))
    (def g (fiber/new (fn [] (string "answer=" (e/emit :ask nil)))))
    (t/eq "answer=replaced" (e/run-fiber ctx g))))

(t/test "non-effect yields are rejected"
  (fn []
    (def ctx (h/make-harness))
    (def f (fiber/new (fn [] (yield :not-an-effect) 1)))
    (t/raises (fn [] (e/run-fiber ctx f)) "non-effect")))

(t/test "on-effect hook sees every effect"
  (fn []
    (def ctx (h/make-harness))
    (h/handle ctx :a (fn [p next c] 1))
    (h/handle ctx :b (fn [p next c] 2))
    (def seen @[])
    (def f (fiber/new (fn [] (e/emit :a nil) (e/emit :b nil) :done)))
    (t/eq :done (e/run-fiber ctx f {:on-effect (fn [c tag payload fib] (array/push seen tag))}))
    (t/eq @[:a :b] seen)))

(t/run "effects")
