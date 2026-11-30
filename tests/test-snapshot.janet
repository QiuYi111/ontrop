(import ./harness :as t)
(import ../src/jagent/agent :as agent)
(import ../src/jagent/snapshot :as snap)
(import ../src/jagent/ui :as ui)
(import ../src/jagent/session :as session)
(import ../src/jagent/util :as u)

(setdyn :jagent/snapshot-dir "/tmp/jagent-test-snapshots")
(setdyn :jagent/session-dir "/tmp/jagent-test-sessions")

(defn- new-agent [script]
  (agent/make-agent {:overrides @{:provider :mock :model "mock" :max-steps 8}
                     :ui (ui/null-ui)
                     :mock-script script}))

(t/test "snapshot captures a suspended fiber and restores it"
  (fn []
    (def a (new-agent @[{:content "" :tool-calls @[{:id "c1" :name "bash"
                                                     :arguments @{:command "echo original"}}]}
                        {:content "finished"} ]))
    (def snap-file @{:path nil})
    (def r (agent/run a "go" {:on-effect
                              (fn [ctx tag payload fiber]
                                (when (= :tool/exec tag)
                                  (put snap-file :path ((snap/take ctx fiber [tag payload]
                                                                {:tag (string "test-" (os/time))})
                                                     :path))))}))
    (t/eq "finished" (r :content))
    (t/ok (snap-file :path) "snapshot written")
    (def payload (snap/load (snap-file :path)))
    (t/eq :tool/exec ((payload :pending) 0))
    (t/eq :pending (fiber/status (payload :fiber)))))

(t/test "restore forks execution with an injected effect result"
  (fn []
    (def a (new-agent @[{:content "" :tool-calls @[{:id "c1" :name "bash"
                                                     :arguments @{:command "echo original"}}]}
                        {:content "after-injection"}]))
    (def snap-file @{:path nil})
    (agent/run a "go" {:on-effect (fn [ctx tag payload fiber]
                                    (when (= :tool/exec tag)
                                      (put snap-file :path
                                              ((snap/take ctx fiber [tag payload]
                                                          {:tag (string "inject-" (os/time))})
                                               :path))))})
    (def payload (snap/load (snap-file :path)))
    (def r (snap/resume payload {:value {:content "INJECTED" :is-error false}
                                 :branch true}))
    (t/eq "after-injection" (r :content))
    # the restored session contains the injected tool result
    (def sess ((payload :ctx) :session))
    (def tools (session/tool-calls sess))
    (t/eq "INJECTED" ((last tools) :content))))

(t/test "two restores of one snapshot are independent branches"
  (fn []
    (def a (new-agent @[{:content "" :tool-calls @[{:id "c1" :name "bash"
                                                     :arguments @{:command "echo x"}}]}
                        {:content "common"}]))
    (def snap-file @{:path nil})
    (agent/run a "go" {:on-effect (fn [ctx tag payload fiber]
                                    (when (= :tool/exec tag)
                                      (put snap-file :path
                                              ((snap/take ctx fiber [tag payload]
                                                          {:tag (string "branch-" (os/time))})
                                               :path))))})
    (def p1 (snap/load (snap-file :path)))
    (def p2 (snap/load (snap-file :path)))
    (t/ok (not= (p1 :ctx) (p2 :ctx)) "contexts are separate objects")
    (t/eq (session/tool-calls (p1 :ctx)) (session/tool-calls (p2 :ctx)))))

(t/test "snapshot describe reports metadata"
  (fn []
    (def a (new-agent @[{:content "" :tool-calls @[{:id "c1" :name "bash"
                                                     :arguments @{:command "true"}}]}
                        {:content "done"}]))
    (def snap-file @{:path nil})
    (agent/run a "go" {:on-effect (fn [ctx tag payload fiber]
                                    (when (= :tool/exec tag)
                                      (put snap-file :path
                                              ((snap/take ctx fiber [tag payload]
                                                          {:tag (string "describe-" (os/time))})
                                               :path))))})
    (def d (snap/describe (snap-file :path)))
    (t/eq :tool/exec ((d :pending) 0))
    (t/ok (some |(= :core $) (d :plugins)))))

(t/test "snapshot list finds files"
  (fn []
    (def a (new-agent @[{:content "" :tool-calls @[{:id "c1" :name "bash"
                                                     :arguments @{:command "true"}}]}
                        {:content "done"}]))
    (agent/run a "go"
               {:on-effect
                (fn [ctx tag payload fiber]
                  (when (= :tool/exec tag)
                    (snap/take ctx fiber [tag payload]
                               {:tag (string "list-" (os/time))}))) })
    (t/ok (>= (length (snap/list-snapshots)) 1))))

(t/run "snapshot")
