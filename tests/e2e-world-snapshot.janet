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
    (os/execute ["/bin/sh" "-c" (string "cd " (u/sh-quote ws) " && git init -q && git add -A && git -c user.name=test -c user.email=test@example.com commit -qm init")] :p)
    (def head-before (sh-out (string "cd " (u/sh-quote ws) " && git rev-parse HEAD")))
    # Uncommitted edit in workspace
    (u/write-file (string ws "/app.txt") "dirty-at-snap\n")

    (setdyn :ontrop/snapshot-dir (string tmp "/snaps"))
    (setdyn :ontrop/session-dir (string tmp "/sess"))
    (def old-cwd (os/cwd))
    (try
      (do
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
        (protect (os/execute ["/bin/rm" "-rf" tmp] :p)))
      ([e _]
       (os/cd old-cwd)
       (core/dispose! :mod/git-world)
       (protect (os/execute ["/bin/rm" "-rf" tmp] :p))
       (error e)))))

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

(t/test "standalone binary REPL /snap + /restore rewinds Mind+World across processes and preserves /tree"
  (fn []
    (def tmp (string "/tmp/ontrop-repl-tt-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def ws (string tmp "/repo"))
    (def snap-dir (string tmp "/snaps"))
    (def sess-dir (string tmp "/sessions"))
    (u/ensure-dir ws)
    (u/ensure-dir (string tmp "/mods"))
    (u/ensure-dir snap-dir)
    (u/ensure-dir sess-dir)
    (os/execute ["/bin/cp" "build/ontrop" (string tmp "/ontrop")] :p)

    (u/write-file (string ws "/app.txt") "v0\n")
    (u/write-file (string ws "/README.md") "v1\n")
    (os/execute ["/bin/sh" "-c" (string "cd " (u/sh-quote ws) " && git init -q && git add -A && git -c user.name=test -c user.email=test@example.com commit -qm init")] :p)
    # Uncommitted untracked draft present at snapshot time
    (u/write-file (string ws "/notes.txt") "keep-me\n")
    (def head-before (sh-out (string "cd " (u/sh-quote ws) " && git rev-parse HEAD")))

    (def mock-a (string tmp "/mock_a.janet"))
    (u/write-file mock-a
                  (string/join
                   @["@[{:content \"editing\""
                     "   :tool-calls @[{:id \"c1\" :name \"write\" :arguments @{:path \"app.txt\" :content \"broken-A\\n\"}}"
                     "                 {:id \"c2\" :name \"write\" :arguments @{:path \"README.md\" :content \"v2-broken\\n\"}}]}"
                     "  {:content \"extra\""
                     "   :tool-calls @[{:id \"c3\" :name \"write\" :arguments @{:path \"extra.txt\" :content \"junk\\n\"}}]}"
                     "  {:content \"branch A done\"}]"]
                   "\n"))

    (def mock-b (string tmp "/mock_b.janet"))
    (u/write-file mock-b
                  (string/join
                   @["@[{:content \"pivoting safely\""
                     "   :tool-calls @[{:id \"b1\" :name \"write\" :arguments @{:path \"app.txt\" :content \"safe-B\\n\"}}]}"
                     "  {:content \"branch B done\"}]"]
                   "\n"))

    (def env-base (string "cd " (u/sh-quote ws)
                          " && env -i HOME=" (u/sh-quote tmp)
                          " PATH=/usr/bin:/bin"
                          " ONTROP_MODS_DIR=" (u/sh-quote (string tmp "/mods"))
                          " ONTROP_SESSION_DIR=" (u/sh-quote sess-dir)
                          " ONTROP_SNAPSHOT_DIR=" (u/sh-quote snap-dir)
                          " " (u/sh-quote (string tmp "/ontrop")) " "))

    (defn run-repl [script-path stdin-txt]
      (def p (os/spawn ["/bin/sh" "-c"
                        (string env-base "--provider mock --script " (u/sh-quote script-path)
                                " --no-color --no-setup --safe")]
                       :p {:in :pipe :out :pipe :err :out}))
      (ev/write (p :in) stdin-txt)
      (ev/close (p :in))
      (def out @"")
      (while true
        (def c (ev/read (p :out) 65536))
        (if (nil? c) (break) (buffer/push-string out c)))
      {:code (os/proc-wait p) :out (string out)})

    # Process 1: /snap before-edit -> Branch A mutates app.txt, README.md, extra.txt
    (def p1 (run-repl mock-a "/snap before-edit\nrefactor app\n/snapshots\n/quit\n"))
    (t/eq 0 (p1 :code))
    (t/ok (= :file (os/stat (string snap-dir "/before-edit.jimage") :mode)))
    (t/ok (= :file (os/stat (string snap-dir "/before-edit.jimage.world") :mode)))
    (t/ok (string/find "before-edit.jimage" (p1 :out)))
    (t/ok (string/find "world " (p1 :out)))
    (t/eq "broken-A" (string/trim (u/read-file (string ws "/app.txt"))))
    (t/eq "v2-broken" (string/trim (u/read-file (string ws "/README.md"))))
    (t/ok (= :file (os/stat (string ws "/extra.txt") :mode)))
    (t/eq head-before (sh-out (string "cd " (u/sh-quote ws) " && git rev-parse HEAD")))
    (t/eq "" (sh-out (string "cd " (u/sh-quote ws) " && git diff --cached --name-only")))

    # Process 2: /restore before-edit <redirect> -> rewinds World + pivots Mind to Branch B
    (def p2 (run-repl mock-b "/restore before-edit keep README v1 and write safe-B\n/tree\n/quit\n"))
    (t/eq 0 (p2 :code))
    (t/eq "safe-B" (string/trim (u/read-file (string ws "/app.txt"))))
    (t/eq "v1" (string/trim (u/read-file (string ws "/README.md"))))
    (t/eq nil (os/stat (string ws "/extra.txt") :mode))
    (t/eq "keep-me" (string/trim (u/read-file (string ws "/notes.txt"))))
    (t/eq head-before (sh-out (string "cd " (u/sh-quote ws) " && git rev-parse HEAD")))
    (t/eq "" (sh-out (string "cd " (u/sh-quote ws) " && git diff --cached --name-only")))
    (t/ok (string/find "rewind <-" (p2 :out)))
    (t/ok (string/find "branch B done" (p2 :out)))
    (t/ok (string/find "branch A done" (p2 :out)))

    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/run "e2e-world-snapshot")
