# mods/core/world-snap.janet -- Mind (Fiber) + World (temporary-index git write-tree) snapshots.

(import ../../kernel/core :as core)
(import ../../kernel/snapshot :as snap)
(import ../../kernel/util :as u)

(defn- sh-run [cmd]
  (def p (os/spawn ["/bin/sh" "-c" cmd] :p {:out :pipe :err :out}))
  (def buf @"")
  (while true
    (def chunk (ev/read (p :out) 4096))
    (if (nil? chunk) (break) (buffer/push-string buf chunk)))
  (def code (os/proc-wait p))
  {:code code :out (string/trim (string buf))})

(defn world-path [snap-path]
  (string snap-path ".world"))

(defn read-world [snap-path]
  (def wp (world-path snap-path))
  (when (= :file (os/stat wp :mode))
    (def r (protect (parse (u/read-file wp))))
    (when (and (r 0) (dictionary? (r 1)))
      (r 1))))

(defn capture-world [dir]
  (def d (or dir (os/cwd)))
  (def rr (sh-run (string "cd " (u/sh-quote d) " && git rev-parse --show-toplevel 2>/dev/null")))
  (when (and (= 0 (rr :code)) (not (empty? (rr :out))))
    (def root (rr :out))
    (def idx (string "/tmp/ontrop-widx-" (os/time) "-" (math/floor (* 1000000 (math/random)))))
    (def r (sh-run (string "cd " (u/sh-quote root)
                           " && GIT_INDEX_FILE=" (u/sh-quote idx) " git add -A"
                           " && GIT_INDEX_FILE=" (u/sh-quote idx) " git write-tree")))
    (protect (os/rm idx))
    (when (and (= 0 (r :code)) (not (empty? (r :out))))
      {:tree (r :out) :root root :cwd d})))

(defn restore-world! [snap-path]
  (when-let [w (read-world snap-path)]
    (def tree (w :tree))
    (def root (w :root))
    (when (and tree root (= :directory (os/stat root :mode)))
      (def idx (string "/tmp/ontrop-widx-" (os/time) "-" (math/floor (* 1000000 (math/random)))))
      (def r (sh-run (string "cd " (u/sh-quote root)
                             " && GIT_INDEX_FILE=" (u/sh-quote idx) " git read-tree " (u/sh-quote tree)
                             " && GIT_INDEX_FILE=" (u/sh-quote idx) " git checkout-index -a -f"
                             " && GIT_INDEX_FILE=" (u/sh-quote idx) " git clean -fd -q")))
      (protect (os/rm idx))
      (when (not= 0 (r :code))
        (error (string "world restore failed: " (r :out))))
      {:tree tree :root root})))

(defn init! [ctx]
  (core/advice! 'snapshot/take
                (fn [orig c fiber pending &opt opts]
                  (def res (orig c fiber pending opts))
                  (def dir (or (u/get-in c [:config :cwd]) (os/cwd)))
                  (if-let [w (capture-world dir)]
                    (do
                      (u/write-file (world-path (res :path)) (string/format "%j\n" w))
                      (merge res {:world-tree (w :tree) :world-root (w :root)}))
                    res)))
  (core/advice! 'snapshot/resume
                (fn [orig loaded &opt opts]
                  (when (and opts (opts :restore-world) (opts :path))
                    (restore-world! (opts :path)))
                  (orig loaded opts)))
  nil)
