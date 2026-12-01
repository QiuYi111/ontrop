(import ./harness :as t)
(import ../src/ontrop/harness :as h)
(import ../src/ontrop/util :as u)

(t/test "make-harness has empty registries"
  (fn []
    (def ctx (h/make-harness))
    (t/eq 0 (length (ctx :plugins)))
    (t/eq 0 (length (ctx :tools)))
    (t/eq 0 (length (ctx :handlers)))
    (t/eq @[] (ctx :order))))

(t/test "attach records cleanups in mount order (LIFO)"
  (fn []
    (def ctx (h/make-harness))
    (def order @[])
    (def p {:name :demo
            :setup (fn [c]
                     (h/add-tool c {:name "a" :fn (fn [x c] 1)})
                     (h/add-tool c {:name "b" :fn (fn [x c] 2)})
                     nil)})
    (h/mount ctx p)
    (t/eq @["a" "b"] (h/tool-names ctx))
    (h/unmount ctx :demo)
    (t/eq @[] (h/tool-names ctx))
    (t/eq 0 (length (ctx :plugins)))))

(t/test "overlapping registrations restore the previous value"
  (fn []
    (def ctx (h/make-harness))
    (def a {:name :a :setup (fn [c]
                              (h/add-tool c {:name "x" :fn (fn [args c] 1)})
                              (h/provide c :svc :a)
                              (h/register-command! c {:name "cmd" :run (fn [c a] "a")})
                              nil)})
    (def b {:name :b :setup (fn [c]
                              (h/add-tool c {:name "x" :fn (fn [args c] 2)})
                              (h/provide c :svc :b)
                              (h/register-command! c {:name "cmd" :run (fn [c a] "b")})
                              nil)})
    (h/mount ctx a)
    (h/mount ctx b)
    (t/eq 2 (((h/tool ctx "x") :fn) @{} ctx))
    (t/eq :b (h/service ctx :svc))
    (t/eq "b" (((h/command ctx "cmd") :run) ctx @[]))
    (h/unmount ctx :b)
    (t/eq 1 (((h/tool ctx "x") :fn) @{} ctx))
    (t/eq :a (h/service ctx :svc))
    (t/eq "a" (((h/command ctx "cmd") :run) ctx @[]))
    (h/unmount ctx :a)
    (t/eq nil (h/tool ctx "x"))
    (t/eq nil (h/service ctx :svc))
    (t/eq nil (h/command ctx "cmd"))))

(t/test "failed remount restores the old plugin"
  (fn []
    (def ctx (h/make-harness))
    (def good {:name :p :setup (fn [c]
                                 (h/add-tool c {:name "x" :fn (fn [a c] 1)})
                                 nil)})
    (h/mount ctx good)
    (t/raises
     (fn []
       (h/remount ctx {:name :p :setup (fn [c]
                                         (h/add-tool c {:name "x" :fn (fn [a c] 2)})
                                         (error "new setup failed"))}))
     "new setup failed")
    (t/eq 1 (((h/tool ctx "x") :fn) @{} ctx))
    (t/eq @[:p] (ctx :order))))

(t/test "interceptors wrap newest-outermost"
  (fn []
    (def ctx (h/make-harness))
    (h/handle ctx :x (fn [p next c] (string "core:" p)))
    (h/intercept ctx :x (fn [p next c] (string "first(" (next p) ")")))
    (h/intercept ctx :x (fn [p next c] (string "second(" (next p) ")")))
    (t/eq "second(first(core:hi))" (h/dispatch ctx :x "hi"))))

(t/test "unmount removes interceptors and services"
  (fn []
    (def ctx (h/make-harness))
    (def p {:name :svc
            :setup (fn [c]
                     (h/handle c :ping (fn [x n c] "pong"))
                     (h/intercept c :ping (fn [x n c] (n x)))
                     (h/provide c :answer 42)
                     nil)})
    (h/mount ctx p)
    (t/ok (h/handled? ctx :ping))
    (t/eq 42 (h/service ctx :answer))
    (h/unmount ctx :svc)
    (t/not-ok (h/handled? ctx :ping))
    (t/eq nil (h/service ctx :answer))))

(t/test "dependencies are enforced"
  (fn []
    (def ctx (h/make-harness))
    (t/raises (fn [] (h/mount ctx {:name :child :deps @[:missing]
                                   :setup (fn [c] nil)}))
              "requires")))

(t/test "failed setup rolls back partial registrations"
  (fn []
    (def ctx (h/make-harness))
    (t/raises
     (fn []
       (h/mount ctx {:name :bad
                     :setup (fn [c]
                              (h/add-tool c {:name "leak" :fn (fn [x c] 1)})
                              (h/provide c :leak 1)
                              (error "boom"))}))
     "boom")
    (t/eq @[] (h/tool-names ctx))
    (t/eq nil (h/service ctx :leak))
    (t/eq 0 (length (ctx :plugins)))))

(t/test "duplicate mount is rejected"
  (fn []
    (def ctx (h/make-harness))
    (def p {:name :dup :setup (fn [c] nil)})
    (h/mount ctx p)
    (t/raises (fn [] (h/mount ctx p)) "already mounted")))

(t/test "remount hot-swaps implementation"
  (fn []
    (def ctx (h/make-harness))
    (h/mount ctx {:name :p :version 1
                  :setup (fn [c] (h/handle c :v (fn [x n c] 1)))})
    (t/eq 1 (h/dispatch ctx :v nil))
    (h/remount ctx {:name :p :version 2
                    :setup (fn [c] (h/handle c :v (fn [x n c] 2)))})
    (t/eq 2 (h/dispatch ctx :v nil))
    (t/eq 2 ((get (ctx :plugins) :p) :version))))

(t/test "clone-harness isolates tools and handlers"
  (fn []
    (def ctx (h/make-harness))
    (h/handle ctx :x (fn [p n c] "live"))
    (h/add-tool ctx {:name "live" :fn (fn [a c] 1)})
    (def cand (h/clone-harness ctx))
    (h/add-tool cand {:name "candidate" :fn (fn [a c] 2)})
    (h/handle cand :y (fn [p n c] "candidate-only"))
    (t/eq @["candidate" "live"] (h/tool-names cand))
    (t/eq @["live"] (h/tool-names ctx))
    (t/eq "candidate-only" (h/dispatch cand :y nil))
    (t/eq "live" (h/dispatch cand :x nil))
    (t/eq "live" (h/dispatch ctx :x nil))
    (t/raises (fn [] (h/dispatch ctx :y nil)) "unhandled effect")))

(t/test "tool specs are sorted and JSON-shaped"
  (fn []
    (def ctx (h/make-harness))
    (h/add-tool ctx {:name "b" :description "B"
                     :parameters {:type "object" :properties @{}} :fn (fn [a c] 1)})
    (h/add-tool ctx {:name "a" :description "A" :fn (fn [a c] 1)})
    (def specs (h/tool-specs ctx))
    (t/eq @["a" "b"] (map |($ :name) specs))
    (t/eq "object" (get-in (specs 0) [:parameters :type]))))

(t/test "state and config accessors"
  (fn []
    (def ctx (h/make-harness))
    (h/set-config ctx :model "m")
    (t/eq "m" (h/config ctx :model))
    (t/eq 7 (h/config ctx :missing 7))
    (h/state-set ctx :n 1)
    (t/eq 1 (h/state-get ctx :n))))

(t/run "harness")
