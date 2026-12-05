
(import ./harness :as t)
(import ../src/kernel/core :as core)
(import ../src/kernel/effects :as effects)
(import ../src/kernel/snapshot :as snap)
(import ../src/kernel/env :as env)
(import ../src/mods/core/session :as session)
(import ../src/mods/core/sandbox :as sandbox)

(t/test "non-LIFO dispose! does not clobber later scope overrides"
  (fn []
    (def ctx (core/make-ctx))
    (core/scope :s1
      (core/defun calc [x] (+ x 1))
      (core/reg/add! ctx :tools {:name "t" :fn (fn [a _] "s1")} "t")
      (core/reg/add! ctx :commands {:name "cmd" :run (fn [_ _] "s1")} "cmd"))
    (core/scope :s2
      (core/defun calc [x] (+ x 2))
      (core/reg/add! ctx :tools {:name "t" :fn (fn [a _] "s2")} "t")
      (core/reg/add! ctx :commands {:name "cmd" :run (fn [_ _] "s2")} "cmd"))

    (t/eq 12 (core/call 'calc [10]))
    (t/eq "s2" (((core/reg/get ctx :tools "t") :fn) @{} ctx))
    (t/eq "s2" (((core/reg/get ctx :commands "cmd") :run) ctx @[]))

    (core/dispose! :s1)
    (t/eq 12 (core/call 'calc [10]))
    (t/eq "s2" (((core/reg/get ctx :tools "t") :fn) @{} ctx))
    (t/eq "s2" (((core/reg/get ctx :commands "cmd") :run) ctx @[]))

    (core/dispose! :s2)
    (t/eq nil (core/reg/get ctx :tools "t"))
    (t/eq nil (core/reg/get ctx :commands "cmd"))

    # Last base is gone: the symbol must be unbound, not a ghost closure.
    (t/raises (fn [] (core/call 'calc [10])) "undefined defun")
    (t/eq nil (find |(= $ 'calc) (core/list-fns)) "calc dropped from list-fns")))

(t/test "defun + advice! + revert! hot-swap live callers without recompile"
  (fn []
    (core/scope :fn-base
      (core/defun greet [who] (string "hi " who)))
    (defn caller [w] (core/call 'greet [w]))
    (t/eq "hi world" (caller "world"))

    (core/scope :fn-adv
      (core/advice! 'greet (fn [orig who] (string "[" (orig who) "]"))))
    (t/eq "[hi world]" (caller "world"))

    (core/scope :fn-ov
      (core/defun greet [who] (string "yo " who)))
    (t/eq "[yo world]" (caller "world"))

    (core/dispose! :fn-adv)
    (t/eq "yo world" (caller "world"))

    (core/revert! 'greet)
    (t/eq "hi world" (caller "world"))

    (core/dispose! :fn-ov)
    (core/dispose! :fn-base)))

(t/test "full Janet env supports let, try, eachp, short-fn, defun, scope"
  (fn []
    (def ctx (core/make-ctx))
    (def res
      (core/scope :env-test
        (env/eval-source
         (string/join
          @["(defun local-fn [n] (+ n 5))"
            "(let [xs @[1 2]]"
            "  (array/push xs 3)"
            "  (def doubled (map |(* $ 2) xs))"
            "  (var sum 0)"
            "  (eachp [i v] {:a 10 :b 20} (+= sum v))"
            "  (try (error \"boom\") ([e] nil))"
            "  [doubled sum (local-fn 10)])"]
          "\n")
         {:extra {'ctx ctx}})))
    (t/eq @[2 4 6] (res 0))
    (t/eq 30 (res 1))
    (t/eq 15 (res 2))
    (core/dispose! :env-test)))

(t/test "snapshot take -> load -> resume strips transient state and preserves resume"
  (fn []
    (def snap-dir (string "/tmp/ontrop-test-snap-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (setdyn :ontrop/snapshot-dir snap-dir)
    (def ctx (core/make-ctx))
    (put ctx :state @{:steer @[] :cancelled false :repl/live-env @{:x 1} :repl/state @{:raw-tty true}})
    (put ctx :session (session/make-session {:id "snap-s1"}))
    (core/scope :snap-test
      (session/init! ctx)
      (core/handle ctx :ping (fn [p _ _] (string "pong:" p)))
      (core/handle ctx :check-state
                   (fn [v _ c]
                     {:got v
                      :transient-stripped (and (nil? (get-in c [:state :repl/state]))
                                               (nil? (get-in c [:state :repl/live-env])))})))
    (var shot-path nil)
    (def f (fiber/new (fn []
                        (def r (effects/emit :ping "hello"))
                        (effects/emit :check-state r))))
    (effects/run-fiber ctx f
                       {:on-effect (fn [c tag payload fib]
                                     (when (= tag :ping)
                                       (set shot-path ((snap/take c fib [tag payload] {:tag "t1"}) :path))))})
    (t/ok shot-path)
    (def loaded (snap/load shot-path))
    (def res (snap/resume loaded {:value "injected"}))
    (t/eq "injected" (res :got))
    (t/eq true (res :transient-stripped))
    (core/dispose! :snap-test)
    (protect (os/execute ["/bin/rm" "-rf" snap-dir] :p))))

(t/test ",expr and eval rentals are disposable without restart (eval/rent)"
  (fn []
    (def ctx (core/make-ctx))

    (core/scope :s-harness
      (core/reg/add! ctx :commands {:name "keep" :run (fn [_ _] "kept")} "keep"))
    (def caps {"ctx" ctx})

    (sandbox/eval-code "(do (core/reg/add! ctx :commands {:name \"junk\" :run (fn [_ _] \"j\")} \"junk\") :ok)"
                       {:caps caps})
    (sandbox/eval-code "(do (core/handle ctx :probe/eff (fn [p n c] {:tag :leaked})) :ok)" {:caps caps})

    (t/ok (core/reg/get ctx :commands "junk") "rented command is live")
    (t/ok (core/handled? ctx :probe/eff) "rented handler is live")

    (core/dispose! :eval/rent)

    (t/eq nil (core/reg/get ctx :commands "junk") "rented command gone")
    (t/eq false (core/handled? ctx :probe/eff) "rented handler gone")
    (t/ok (core/reg/get ctx :commands "keep") "harness command untouched")
    (core/dispose! :s-harness)))

(t/test "fiber/new rejects non-functions without reading a bad pointer"
  (fn []
    (t/eq false (first (protect (fiber/new 123))))
    (t/eq false (first (protect (fiber/new print))))
    (core/scope :fiber-cell
      (core/defun cell-body [] :ok))
    (def cell (get (core/fn-bindings) 'cell-body))
    (t/ok (= :ontrop/live-fn (type cell)) "defun produced a cell")
    (core/live-fn-set! cell (fn [] :ran))
    (def fib (fiber/new cell))
    (t/eq :fiber (type fib) "live-fn cell is accepted by fiber/new")
    (t/eq :ran (resume fib) "cell fiber runs its implementation")
    (core/dispose! :fiber-cell)))

(t/test "fiber/new rejects a cell bound to a cfunction"
  (fn []
    (core/scope :fiber-cfun
      (core/defun cfun-body [] :ok))
    (def cell (get (core/fn-bindings) 'cfun-body))
    (core/live-fn-set! cell print)
    (t/eq false (first (protect (fiber/new cell))))
    (core/dispose! :fiber-cfun)))

(t/test "live-fn-set! nil unbinds a cell; a later defun revives the same call site"
  (fn []
    (core/dispose! :ghost)
    (core/scope :ghost
      (core/defun ghost [x] (+ x 1)))
    (defn caller-ghost [x] (core/call 'ghost [x]))
    (t/eq 3 (caller-ghost 2))
    (def cell (get (core/fn-bindings) 'ghost))
    (t/ok cell "defun published a cell")

    # Unbind through the raw C entry point: legal, and calls must panic.
    (t/eq nil (core/live-fn-set! cell nil))
    (t/raises (fn [] (core/call 'ghost [1])) "undefined defun")

    # Rebinding the same cell revives it without a new lookup.
    (core/live-fn-set! cell (fn [x] (* x 10)))
    (t/eq 20 (caller-ghost 2) "call site sees the new implementation")

    # dispose! of the last base drops the symbol entirely.
    (core/dispose! :ghost)
    (t/raises (fn [] (caller-ghost 2)) "undefined defun")
    (t/eq nil (find |(= $ 'ghost) (core/list-fns)) "ghost dropped from list-fns")

    # A later defun of the same symbol revives existing call sites.
    (core/scope :ghost2
      (core/defun ghost [x] (+ x 100)))
    (t/eq 102 (caller-ghost 2) "old closure revived by re-defun")
    (t/ok (find |(= $ 'ghost) (core/list-fns)) "ghost listed again")
    (core/dispose! :ghost2)))

(t/run "e2e-kernel")
