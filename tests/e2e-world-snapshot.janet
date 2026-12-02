# tests/e2e-world-snapshot.janet -- Static architecture invariants, Mind+World git write-tree branching, & <250KB snapshots.

(import ./harness :as t)
(import ../src/main :as app)
(import ../src/kernel/core :as core)
(import ../src/kernel/snapshot :as snap)
(import ../src/kernel/util :as u)

(defn- walk-janet [dir]
  (def out @[])
  (each entry (os/dir dir)
    (def p (string dir "/" entry))
    (def st (os/stat p))
    (cond
      (= :directory (st :mode)) (array/concat out (walk-janet p))
      (string/has-suffix? ".janet" entry) (array/push out p)))
  out)

(defn- sh-out [cmd]
  (def p (os/spawn ["/bin/sh" "-c" cmd] :p {:out :pipe :err :out}))
  (def buf @"")
  (while true (def c (ev/read (p :out) 4096)) (if (nil? c) (break) (buffer/push-string buf c)))
  (os/proc-wait p)
  (string/trim (string buf)))

(t/test "static invariants: pure 4-primitive kernel, zero ctx :ui, zero DI residue, zero opencode in core"
  (fn []
    (def core-txt (u/read-file "src/kernel/core.janet"))
    (each banned @["add-tool" "register-command!" "provide" "service"]
      (t/ok (nil? (string/find banned core-txt)) (string "core.janet must not contain " banned)))

    (each f (walk-janet "src")
      (def txt (u/read-file f))
      (t/ok (nil? (string/find "(ctx :ui)" txt)) (string f " has (ctx :ui)"))
      (t/ok (nil? (string/find "(c :ui)" txt)) (string f " has (c :ui)"))
      (t/ok (nil? (string/find "put ctx :ui" txt)) (string f " has put ctx :ui"))
      (t/ok (nil? (string/find "h/provide" txt)) (string f " has h/provide"))
      (t/ok (nil? (string/find "h/service" txt)) (string f " has h/service")))

    (each cf @["src/mods/core/llm.janet" "src/mods/core/config.janet"]
      (def txt (u/read-file cf))
      (t/ok (nil? (string/find "opencode" txt)) (string cf " must not mention opencode")))))

(t/test "Mind + World git write-tree advice! branches files without touching real git index/HEAD"
  (fn []
    (def tmp (string "/tmp/ontrop-world-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def ws (string tmp "/repo"))
    (u/ensure-dir ws)
    (u/write-file (string ws "/app.txt") "base\n")
    (os/execute ["/bin/sh" "-c" (string "cd " (u/sh-quote ws) " && git init -q && git add -A && git commit -qm init")] :p)
    (def head-before (sh-out (string "cd " (u/sh-quote ws) " && git rev-parse HEAD")))
    # Uncommitted edit in workspace
    (u/write-file (string ws "/app.txt") "dirty-at-snap\n")

    (setdyn :ontrop/snapshot-dir (string tmp "/snaps"))
    (setdyn :ontrop/session-dir (string tmp "/sess"))
    (def old-cwd (os/cwd))
    (def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock :cwd ws} :safe true}))

    (core/scope :mod/git-world
      (core/advice! 'snapshot/take
                    (fn [orig c fiber pending &opt opts]
                      (def res (orig c fiber pending opts))
                      (def idx (string tmp "/tmp-idx-" (math/floor (* 100000 (math/random)))))
                      (def tree (sh-out (string "cd " (u/sh-quote ws) " && GIT_INDEX_FILE=" (u/sh-quote idx)
                                                " git add -A && GIT_INDEX_FILE=" (u/sh-quote idx) " git write-tree")))
                      (protect (os/rm idx))
                      (merge res {:world-tree tree}))))

    (put (ctx :config) :mock-script
         @[{:content "w" :tool-calls @[{:id "c1" :name "write" :arguments @{:path "app.txt" :content "branch-a\n"}}]}
           {:content "done-a"}])

    (var tree-sha nil)
    (var shot-path nil)
    (core/dispatch ctx :agent/turn
                   {:input "edit"
                    :opts {:on-effect (fn [c tag payload fib]
                                        (when (= tag :tool/exec)
                                          (def r (snap/take c fib [tag payload] {:tag "w1"}))
                                          (set shot-path (r :path))
                                          (set tree-sha (r :world-tree))))}})

    # Live branch A wrote "branch-a"
    (t/eq "branch-a" (string/trim (u/read-file (string ws "/app.txt"))))
    # Real git HEAD and staging index were NOT mutated
    (t/eq head-before (sh-out (string "cd " (u/sh-quote ws) " && git rev-parse HEAD")))
    (t/eq "" (sh-out (string "cd " (u/sh-quote ws) " && git diff --cached --name-only")))

    # Materialize Branch B from world-tree -> still has "dirty-at-snap"
    (def ws-b (string tmp "/branch-b"))
    (u/ensure-dir ws-b)
    (os/execute ["/bin/sh" "-c" (string "cd " (u/sh-quote ws) " && git archive " tree-sha " | tar -x -C " (u/sh-quote ws-b))] :p)
    (t/eq "dirty-at-snap" (string/trim (u/read-file (string ws-b "/app.txt"))))

    (os/cd old-cwd)
    (core/dispose! :mod/git-world)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test ":auto-snap-on-error creates compact headless snapshot (< 250 KB)"
  (fn []
    (def snap-dir (string "/tmp/ontrop-wsnap-" (os/time)))
    (def sess-dir (string "/tmp/ontrop-wsnap-sess-" (os/time)))
    (setdyn :ontrop/snapshot-dir snap-dir)
    (setdyn :ontrop/session-dir sess-dir)
    (def ctx (app/make-runtime {:profile :headless
                                :overrides @{:provider :mock :model "mock" :auto-snap-on-error true :max-steps 4}
                                :safe true}))
    (put (ctx :config) :mock-script
         @[{:content "try missing tool"
            :tool-calls @[{:id "t1" :name "nonexistent_tool" :arguments @{}}]
            :usage {:in 10 :out 5}}
           {:content "done" :usage {:in 10 :out 5}}])
    (core/dispatch ctx :agent/turn {:input "go"})
    (def shots (snap/list-snapshots snap-dir))
    (t/ok (> (length shots) 0) "auto-snap should have written a snapshot")
    (def sz ((first shots) :size))
    (t/ok (< sz 256000) (string "headless snapshot too large: " sz " bytes"))
    (protect (os/execute ["/bin/rm" "-rf" snap-dir sess-dir] :p))))

(t/run "e2e-world-snapshot")
