# world-time-travel.janet -- Mind (Fiber) + World (git write-tree) branching via advice!.
#
#   .build/janet-1.43.1/build/janet examples/world-time-travel.janet

(import ../src/main :as app)
(import ../src/kernel/core :as core)
(import ../src/kernel/snapshot :as snap)
(import ../src/kernel/util :as u)

(def tmp (string "/tmp/ontrop-world-demo-" (os/time)))
(def ws (string tmp "/repo"))
(setdyn :ontrop/snapshot-dir (string tmp "/snaps"))
(setdyn :ontrop/session-dir (string tmp "/sess"))
(u/ensure-dir ws)
(u/write-file (string ws "/app.txt") "v0\n")
(os/execute ["/bin/sh" "-c" (string "cd " (u/sh-quote ws) " && git init -q && git add -A && git commit -qm init")] :p)
# Dirty uncommitted edit in working tree (never touches real git index!)
(u/write-file (string ws "/app.txt") "v1-dirty\n")

(defn- sh-out [cmd]
  (def p (os/spawn ["/bin/sh" "-c" cmd] :p {:out :pipe :err :out}))
  (def buf @"")
  (while true (def c (ev/read (p :out) 4096)) (if (nil? c) (break) (buffer/push-string buf c)))
  (os/proc-wait p)
  (string/trim (string buf)))

(defn- git-write-tree [dir]
  (def idx (string tmp "/tmp-idx-" (math/floor (* 100000 (math/random)))))
  (def tree (sh-out (string "cd " (u/sh-quote dir) " && GIT_INDEX_FILE=" (u/sh-quote idx)
                            " git add -A && GIT_INDEX_FILE=" (u/sh-quote idx) " git write-tree")))
  (protect (os/rm idx))
  tree)

(def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock :cwd ws} :safe true}))

(core/scope :mod/git-world
  (core/advice! 'snapshot/take
                (fn [orig c fiber pending &opt opts]
                  (def res (orig c fiber pending opts))
                  (def tree (git-write-tree (u/get-in c [:config :cwd])))
                  (u/write-file (string (res :path) ".tree") tree)
                  (merge res {:world-tree tree})))
  (core/advice! 'snapshot/resume
                (fn [orig loaded &opt opts]
                  (orig loaded opts))))

(put (ctx :config) :mock-script
     @[{:content "writing" :tool-calls @[{:id "c1" :name "write" :arguments @{:path "app.txt" :content "live\n"}}]}
       {:content "done"}])

(var shot-path nil)
(var tree-sha nil)
(core/dispatch ctx :agent/turn
               {:input "edit app.txt"
                :opts {:on-effect (fn [c tag payload fib]
                                    (when (= tag :tool/exec)
                                      (def r (snap/take c fib [tag payload] {:tag "world"}))
                                      (set shot-path (r :path))
                                      (set tree-sha (r :world-tree))))}})

(print "captured Mind + World snapshot:")
(print "  fiber: " shot-path)
(print "  world git tree: " tree-sha)
(print "  live workspace app.txt: " (string/trim (u/read-file (string ws "/app.txt"))))

# Materialize an isolated Branch B workspace from the captured git tree
(def ws-b (string tmp "/branch-b"))
(u/ensure-dir ws-b)
(os/execute ["/bin/sh" "-c" (string "cd " (u/sh-quote ws) " && git archive " tree-sha " | tar -x -C " (u/sh-quote ws-b))] :p)
(print "  branch-b restored app.txt: " (string/trim (u/read-file (string ws-b "/app.txt"))))

(protect (os/execute ["/bin/rm" "-rf" tmp] :p))
