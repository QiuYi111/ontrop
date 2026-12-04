
(import ./util :as u)

(defn- shell-which-posix
  "Resolve `name` with `command -v`. Returns nil when the binary is absent, so
  the caller falls back to its pure-Janet path."
  [name]
  (def p (protect (os/spawn ["/bin/sh" "-c" (string "command -v " name " 2>/dev/null")]
                            :p {:out :pipe})))
  (if (p 0)
    (do
      (def out (protect (ev/read ((p 1) :out) 4096)))
      (protect (os/proc-wait (p 1)))
      (def v (if (and (out 0) (out 1)) (string/trim (string (out 1))) ""))
      (if (empty? v) nil v))
    nil))

(var *cache* @{})

(defn- cached-shell-which [name]
  (if (has-key? *cache* name)
    (get *cache* name)
    (let [found (shell-which-posix name)]
      (put *cache* name found)
      found)))

(defn chmod-private
  "Best-effort 0600 on a written file. Silent: a host that cannot chmod (a
  throwaway config dir, a read-only mount) must not fail the write."
  [path]
  (protect (os/execute ["/bin/chmod" "600" path] :p))
  path)

(defn- drain-pipe
  "Read `pipe` until EOF or `deadline` (seconds, absolute). Returns [text timed-out]."
  [pipe deadline]
  (def out (buffer/new 4096))
  (var timed-out false)
  (var running true)
  (while running
    (def remaining (max 0.001 (- deadline (os/time))))
    (def r (protect (ev/read pipe 8192 nil remaining)))
    (cond
      (not (r 0)) (do (set timed-out true) (set running false))
      (nil? (r 1)) (set running false)
      (when (< (length out) 200000)
        (buffer/push-string out (r 1)))))
  [(string out) timed-out])

(defn- run-searcher
  "Spawn `argv`, wait for it, and report {:ok :tool :out :err}."
  [tool argv timeout]
  (def p (protect (os/spawn argv :p {:out :pipe :err :out})))
  (if (not (p 0))
    {:ok false :tool tool :out "" :err (string (p 1))}
    (do
      (def proc (p 1))
      (def [out timed-out] (drain-pipe (proc :out) (+ (os/time) (or timeout 30))))
      (when timed-out (protect (os/proc-kill proc true)))
      (def code (protect (os/proc-wait proc)))
      {:ok (and (not timed-out) (= 0 (if (code 0) (code 1) -1)))
       :tool tool
       :out out
       :err (if timed-out "timed out" "")})))

(defn- searcher
  "The `(opts) -> {:ok :tool :out :err}` implementation `tools/grep` calls."
  [{:pattern pat :target target :mode mode :literal literal?
    :ignore-case ic? :glob glob :max max-hits :timeout timeout}]
  (cond
    (and (not= mode "peg") (u/shell-which "rg"))
    (do
      (def argv @["rg" "--no-heading" "--line-number" "--color" "never"
                  "--max-count" (string max-hits)])
      (when literal? (array/push argv "-F"))
      (when ic? (array/push argv "-i"))
      (when glob (array/push argv "-g" (string glob)))
      (array/push argv "--" pat target)
      (run-searcher :rg argv timeout))

    (and (= mode "regex") (u/shell-which "grep"))
    (do
      (def argv @["grep" "-rnE" "--exclude-dir=.git" "--exclude-dir=build"
                  "--exclude-dir=.build" "--exclude-dir=node_modules"])
      (when ic? (array/push argv "-i"))
      (array/push argv "--" pat target)
      (run-searcher :grep argv timeout))

    {:ok false :tool :none :out "" :err "no external searcher available"}))

(defn install-searchers!
  "Attach the rg/grep implementation to `kernel/util`."
  []
  (u/install-grep-host! searcher)
  true)

(defn install!
  "Wire the POSIX capabilities into the portable modules. Called once by the
  desktop entry point, before any module that shells out is loaded.

  Composed of the three installers above so each capability can also be taken
  on its own (`install-searchers!` alone, for example, keeps `curl` unavailable)."
  []
  (u/install-shell-which! cached-shell-which)
  (u/install-grep-host! searcher)
  (setdyn :ontrop/chmod chmod-private)
  true)
