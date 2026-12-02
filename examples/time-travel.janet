# time-travel.janet -- execution-state branching, not transcript replay.
#
#   .build/janet-1.43.1/build/janet examples/time-travel.janet

(import ../src/main :as app)
(import ../src/kernel/core :as core)
(import ../src/kernel/snapshot :as snap)
(import ../src/kernel/util :as u)

(setdyn :ontrop/snapshot-dir "/tmp/ontrop-demo-snapshots")
(setdyn :ontrop/session-dir "/tmp/ontrop-demo-sessions")

(def ws (string "/tmp/ontrop-demo-ws-" (os/time)))
(u/ensure-dir ws)
(u/write-file (string ws "/status.txt") "deploy: green\n")

(def script
  @[{:content "Let me check the deploy status."
     :tool-calls @[{:id "c1" :name "read" :arguments @{:path "status.txt"}}]
     :usage {:in 40 :out 12}}
    {:content "Status checked; shipping." :usage {:in 60 :out 8}}])

(def ctx (app/make-runtime
          {:profile :headless
           :overrides @{:provider :mock :model "mock" :cwd ws :max-steps 6}
           :safe true}))
(put (ctx :config) :mock-script script)

(def snap-file @{:path nil})

(print "run a turn, snapshotting the instant before the tool executes")
(def result
  (core/dispatch ctx :agent/turn
                 {:input "check the deploy status and ship"
                  :opts {:on-effect
                         (fn [c tag payload fiber]
                           (when (= :tool/exec tag)
                             (put snap-file :path
                                  ((snap/take c fiber [tag payload]
                                              {:tag "before-read"})
                                   :path))
                             (print (string "  snapshot: " (snap-file :path)))))}}))
(print (string "  live turn finished: " (result :content)))

(def shot (snap/load (snap-file :path)))
(print (string "\nsnapshot size: " (u/format-bytes (u/file-size (snap-file :path)))))
(print (string "suspended on: " ((shot :pending) 0)))
(print (string "fiber status: " (fiber/status (shot :fiber))))

(print "\nbranch A: resume with the real tool result (deterministic replay)")
(def branch-a (snap/resume shot {:branch true}))
(print (string "  -> " (branch-a :content)))

(print "\nbranch B: resume the same instant with a fabricated result")
(def shot-b (snap/load (snap-file :path)))
(def branch-b (snap/resume shot-b
                           {:branch true
                            :value {:content "deploy: RED (injected by time travel)"
                                    :is-error false}}))
(print (string "  -> " (branch-b :content)))
(protect (os/execute ["/bin/rm" "-rf" ws "/tmp/ontrop-demo-snapshots" "/tmp/ontrop-demo-sessions"] :p))
