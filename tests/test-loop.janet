(import ./harness :as t)
(import ../src/jagent/harness :as h)
(import ../src/jagent/ui :as ui)
(import ../src/jagent/session :as session)
(import ../src/jagent/loop :as loop)
(import ../src/jagent/effects :as effects)
(import ../src/jagent/util :as u)
(import ../src/plugins/core :as core)

(defn- make-ctx [script &opt overrides]
  (def ws (string "/tmp/jagent-test-loop-" (os/time) "-" (math/floor (* 10000 (math/random)))))
  (u/ensure-dir ws)
  (def ctx (h/make-harness))
  (put ctx :config (merge {:provider :mock :model "mock" :cwd ws :max-steps 8
                           :context-budget 100000 :color false
                           :mock-script script}
                          (or overrides @{})))
  (put ctx :ui (ui/null-ui))
  (put ctx :state @{:steer @[] :cancelled false :mock-index 0})
  (put ctx :session (session/make-session {:file (string ws "/session.janetl")}))
  (h/mount ctx core/plugin)
  ctx)

(defn- run-loop [ctx input &opt opts]
  (def f (fiber/new (fn [] (loop/loop-fn ctx input))))
  (effects/run-fiber ctx f (or opts @{})))

(t/test "single completion turn appends user and assistant"
  (fn []
    (def ctx (make-ctx @[{:content "hello" :usage {:in 5 :out 2}}]))
    (def r (run-loop ctx "hi"))
    (t/eq "hello" (r :content))
    (t/eq 1 (r :steps))
    (def evs ((ctx :session) :events))
    (t/eq :user ((evs 0) :type))
    (t/eq :assistant ((evs 1) :type))
    (t/eq "hello" ((evs 1) :content))))

(t/test "tool calls are executed and logged"
  (fn []
    (def ctx (make-ctx @[{:content "" :tool-calls @[{:id "c1" :name "write"
                                                     :arguments @{:path "x.txt" :content "data"}}]}
                         {:content "done"}]))
    (run-loop ctx "write x.txt")
    (def evs ((ctx :session) :events))
    (t/eq @[:user :assistant :tool :assistant] (map |($ :type) evs))
    (t/eq "write" ((evs 2) :name))
    (t/eq false ((evs 2) :is-error))
    (t/eq "data" (u/read-file (string ((ctx :config) :cwd) "/x.txt")))))

(t/test "tool errors are fed back to the model"
  (fn []
    (def ctx (make-ctx @[{:content "" :tool-calls @[{:id "c1" :name "read"
                                                     :arguments @{:path "missing.txt"}}]}
                         {:content "recovered"}]))
    (run-loop ctx "read missing")
    (def evs ((ctx :session) :events))
    (t/eq true ((evs 2) :is-error))
    (t/ok (string/find "no such file" ((evs 2) :content)))))

(t/test "steering messages are injected between effects"
  (fn []
    (def ctx (make-ctx @[{:content "" :tool-calls @[{:id "c1" :name "bash"
                                                     :arguments @{:command "true"}}]}
                         {:content "after steer"}]))
    (def st (ctx :state))
    (array/push (st :steer) "please also check docs")
    (run-loop ctx "go")
    (def evs ((ctx :session) :events))
    (t/ok (some |(and (= :user ($ :type)) (string/find "check docs" ($ :content))) evs))))

(t/test "cancel stops the loop"
  (fn []
    (def ctx (make-ctx @[{:content "unreachable"}]))
    (put (ctx :state) :cancelled true)
    (def r (run-loop ctx "go"))
    (t/eq 1 (r :steps))
    (t/eq :cancelled (r :stopped))
    (def evs ((ctx :session) :events))
    (t/eq 1 (length evs))
    (t/eq :user ((evs 0) :type))))

(t/test "max steps bounds runaway tool loops"
  (fn []
    (def calls @[])
    (for i 0 5
      (array/push calls {:content "" :tool-calls @[{:id (string "c" i) :name "bash"
                                                    :arguments @{:command "true"}}]}))
    (def ctx (make-ctx calls {:max-steps 3}))
    (def r (run-loop ctx "loop"))
    (t/eq 3 (r :steps))
    (t/eq :end-turn (r :stopped))))

(t/test "compaction summarizes and rewrites context"
  (fn []
    (def long (string/repeat "word " 400))
    (def ctx (make-ctx @[{:content "" :tool-calls @[{:id "c1" :name "bash"
                                                     :arguments @{:command "true"}}]}
                         {:content "summary of the work"}
                         {:content "final"}]
                        {:context-budget 50 :compact-keep 2}))
    (run-loop ctx long)
    (def evs ((ctx :session) :events))
    (t/ok (some |(= :compaction ($ :type)) evs))))

(t/test "unknown tool is reported not crashed"
  (fn []
    (def ctx (make-ctx @[{:content "" :tool-calls @[{:id "c1" :name "nope" :arguments @{}}]}
                         {:content "ok"}]))
    (run-loop ctx "call nope")
    (def evs ((ctx :session) :events))
    (t/eq true ((evs 2) :is-error))
    (t/ok (string/find "unknown tool" ((evs 2) :content)))))

(t/test "deny-tools policy blocks execution"
  (fn []
    (def ctx (make-ctx @[{:content "" :tool-calls @[{:id "c1" :name "bash"
                                                     :arguments @{:command "echo hi"}}]}
                         {:content "blocked"}]
                        {:deny-tools @["bash"]}))
    (run-loop ctx "run bash")
    (def evs ((ctx :session) :events))
    (t/eq true ((evs 2) :is-error))
    (t/ok (string/find "denied" ((evs 2) :content)))))

(t/run "loop")
