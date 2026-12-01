(import ./harness :as t)
(import ../src/ontrop/agent :as agent)
(import ../src/ontrop/snapshot :as snap)
(import ../src/ontrop/ui :as ui)
(import ../src/ontrop/session :as session)
(import ../src/ontrop/util :as u)

(setdyn :ontrop/snapshot-dir "/tmp/ontrop-test-snapshots")
(setdyn :ontrop/session-dir "/tmp/ontrop-test-sessions")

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

(t/test "two restores of one snapshot inject different worlds"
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
    (def r1 (snap/resume p1 {:value {:content "BRANCH-A" :is-error false} :branch true}))
    (def r2 (snap/resume p2 {:value {:content "BRANCH-B" :is-error false} :branch true}))
    (t/eq "common" (r1 :content))
    (t/eq "common" (r2 :content))
    (def s1 (p1 :ctx))
    (def s2 (p2 :ctx))
    (t/ok (not= s1 s2) "contexts are separate objects")
    (t/eq "BRANCH-A" ((last (session/tool-calls (s1 :session))) :content))
    (t/eq "BRANCH-B" ((last (session/tool-calls (s2 :session))) :content))
    (t/not-ok (string/find "BRANCH-B" (string (string/format "%j" (session/tool-calls (s1 :session))))))
    (t/not-ok (string/find "BRANCH-A" (string (string/format "%j" (session/tool-calls (s2 :session))))))))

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
