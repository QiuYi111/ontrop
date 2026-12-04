
(import ../../kernel/util :as u)
(import ../../kernel/core :as core)
(import ./tools :as tools)

(setdyn :ontrop/ns "tool-bash")

(defn- read-until-eof [pipe deadline]
  (def out (buffer/new 4096))
  (var timed-out false)
  (var running true)
  (while running
    (def remaining (max 0.001 (- deadline (os/time))))
    (def r (protect (ev/read pipe 8192 nil remaining)))
    (cond
      (not (r 0)) (do (set timed-out true) (set running false))
      (nil? (r 1)) (set running false)
      (when (< (length out) (* tools/max-output 2))
        (buffer/push-string out (r 1)))))
  [(string out) timed-out])

(defn bash-fn [args ctx]
  (def cmd (args :command))
  (if (or (nil? cmd) (empty? cmd))
    (tools/err "bash needs :command")
    (do
      (def cwd (if (args :cwd) (tools/resolve-path ctx (args :cwd)) (tools/base-dir ctx)))
      (def timeout (or (args :timeout) 120))
      (def full (string "cd " (u/sh-quote cwd) " && " cmd))
      (def p (protect (os/spawn ["/bin/sh" "-c" full] :p {:out :pipe :err :out})))
      (if (not (p 0))
        (tools/err (string "spawn failed: " (p 1)))
        (do
          (def proc (p 1))
          (def procs (u/get-in ctx [:state :active-procs]))
          (when procs (put procs proc true))
          (def deadline (+ (os/time) timeout))
          (def [output timed-out] (read-until-eof (proc :out) deadline))
          (when timed-out (protect (os/proc-kill proc true)))
          (def code (protect (os/proc-wait proc)))
          (when procs (put procs proc nil))
          (def text
            (string (if timed-out "timed out\n" "")
                    "exit: " (if (code 0) (code 1) "?") "\n"
                    (tools/clip-output output)))
          (if timed-out
            (merge (tools/err text) {:timeout true})
            text))))))

(def tool
  {:name "bash"
   :description "Run a shell command in the workspace (builds, tests, git, external CLIs). Prefer read, grep, glob, or source over bash for ls/cat/sed/grep."
   :parameters {:type "object"
                :properties {:command {:type "string"}
                             :cwd {:type "string"}
                             :timeout {:type "integer"}}
                :required @["command"]}
   :fn bash-fn})

(defn install!
  "Register the `bash` tool on `ctx`. Idempotent: re-registering replaces."
  [ctx]
  (core/reg/add! ctx :tools tool "bash")
  tool)
