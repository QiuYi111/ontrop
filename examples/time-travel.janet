# time-travel.janet -- execution-state branching, not transcript replay.
#
#   janet examples/time-travel.janet
#
# A turn is suspended on [:effect :tool/exec ...]. We marshal the whole live
# continuation (harness + closed-over env + suspended fiber) to ~60-130 KB,
# then resume the *same instant* twice with different tool results. The two
# branches differ in execution, not just in message text.

(import ../src/jagent/agent :as agent)
(import ../src/jagent/snapshot :as snap)
(import ../src/jagent/session :as session)
(import ../src/jagent/ui :as ui)
(import ../src/jagent/util :as u)

(setdyn :jagent/snapshot-dir "/tmp/jagent-demo-snapshots")
(setdyn :jagent/session-dir "/tmp/jagent-demo-sessions")

(def ws (string "/tmp/jagent-demo-ws-" (os/time)))
(u/ensure-dir ws)
(u/write-file (string ws "/status.txt") "deploy: green\n")

(def script
  @[{:content "Let me check the deploy status."
     :tool-calls @[{:id "c1" :name "read" :arguments @{:path "status.txt"}}]
     :usage {:in 40 :out 12}}
    {:content "Status checked; shipping." :usage {:in 60 :out 8}}])

(def a (agent/make-agent
        {:overrides @{:provider :mock :model "mock" :cwd ws :max-steps 6}
         :ui (ui/null-ui)
         :mock-script script}))

(def snap-file @{:path nil})

(print "run a turn, snapshotting the instant before the tool executes")
(def result
  (agent/run a "check the deploy status and ship"
             {:on-effect
              (fn [ctx tag payload fiber]
                (when (= :tool/exec tag)
                  (put snap-file :path
                       ((snap/take ctx fiber [tag payload]
                                   {:tag "before-read"})
                        :path))
                  (print (string "  snapshot: " (snap-file :path)))))}))
(print (string "  live turn finished: " (result :content)))

(def shot (snap/load (snap-file :path)))
(print (string "\nsnapshot size: " (u/format-bytes (u/file-size (snap-file :path)))))
(print (string "suspended on: " ((shot :pending) 0)))
(print (string "fiber status: " (fiber/status (shot :fiber))))

(print "\nbranch A: resume with the real tool result (deterministic replay)")
(def branch-a (snap/resume shot {:branch true}))
(print (string "  -> " (branch-a :content)))
(print (string "  tool said: " (u/one-line
                                ((last (session/tool-calls ((shot :ctx) :session))) :content)
                                120)))

(print "\nbranch B: resume the same instant with a fabricated result")
(def shot-b (snap/load (snap-file :path)))
(def branch-b (snap/resume shot-b
                           {:branch true
                            :value {:content "deploy: RED (injected by time travel)"
                                    :is-error false}}))
(print (string "  -> " (branch-b :content)))
(print (string "  tool said: " ((last (session/tool-calls ((shot-b :ctx) :session))) :content)))

(print "\nthe live harness was never restarted; the models were never re-called")
(print "for the snapshot: both branches continued the *same* suspended fiber.")
(print (string "\nsession logs: "
               (u/get-in (shot :ctx) [:session :file])
               " (branches in " (session/session-dir) ")"))
(print "\ntranscript of branch B:")
(print (session/transcript ((shot-b :ctx) :session)))
