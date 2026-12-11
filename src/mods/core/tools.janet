
(import ../../kernel/util :as u)
(import ../../kernel/json :as json)
(import ../../kernel/sources :as sources)
(import ../../kernel/core :as core)
(import ../../kernel/mods :as mods)
(import ../../kernel/snapshot :as snap)
(import ../../kernel/env :as env)
(import ./session :as session)
(import ./sandbox :as sandbox)

(setdyn :ontrop/ns "tools")

(def default-read-lines 2000)
(def default-read-output-bytes (* 32 1024))
(def max-line-width 2000)
(def max-output 40000)
(def max-read-bytes (* 10 1024 1024))

(defn- base-dir [ctx]
  (or (u/get-in ctx [:config :cwd]) (os/cwd)))

(defn resolve-path [ctx path]
  (def p (u/expand-home (string path)))
  (if (string/has-prefix? "/" p)
    p
    (string (base-dir ctx) "/" p)))

(defn- err [msg]
  {:content (string msg) :is-error true})

(defn- clip [s]
  (u/truncate s max-output "tool output truncated"))

(defn- binary-content? [s]
  (def check-len (min 4096 (length s)))
  (var found false)
  (for i 0 check-len
    (when (= 0 (in s i))
      (set found true)
      (break)))
  found)

(defn- numbered-lines [content start limit &opt max-bytes]
  (def all (u/lines content))
  (def n (length all))
  (def from (max 1 start))
  (if (> from n)
    (string "file has " n " lines; offset " from " is past the end")
    (do
      (def budget (or max-bytes (* 32 1024)))
      (def hard-to (min n (+ from (max 1 limit) -1)))
      (var to (dec from))
      (var used 0)
      (var i (dec from))
      (while (and (<= i (dec hard-to))
                  (<= (+ used 12 (min (length (all i)) max-line-width)) budget))
        (+= used (+ 12 (min (length (all i)) max-line-width)))
        (++ i)
        (set to i))
      (when (< to from)
        (set to from)
        (set used (+ 12 (min (length (all (dec from))) max-line-width))))
      (def buf (buffer/new 4096))
      (buffer/push-string buf
        (string "lines " from "-" to " of " n
                (if (>= to n) " (EOF)" " (more below)")))
      (buffer/push-string buf "\n")
      (for j (dec from) to
        (def line (all j))
        (buffer/push-string
         buf
         (string/format "%6d| %s\n" (inc j) (u/one-line line max-line-width))))
      (when (< to n)
        (buffer/push-string buf
          (string "[Showing lines " from "-" to " of " n
                  ". Call read with offset=" (inc to)
                  " to continue, or use grep to locate symbols.]\n")))
      (string buf))))

(defn read-fn [args ctx]
  (def path (resolve-path ctx (args :path)))
  (def st (os/stat path :mode))
  (cond
    (nil? st) (err (string "no such file: " path))
    (= :directory st)
    (do
      (def entries (sort (os/dir path)))
      (def buf (buffer/new 1024))
      (buffer/push-string buf (string "directory " path "\n"))
      (each e entries
        (def p (string path "/" e))
        (def s (os/stat p :mode))
        (buffer/push-string buf (string (if (= :directory s) "d " "  ") e "\n")))
      (clip (string buf)))
    (do
      (def sz (or (os/stat path :size) 0))
      (when (and (> sz max-read-bytes) (nil? (args :offset)) (nil? (args :limit)))
        (break (err (string "file too large (" (u/format-bytes sz) "); pass :offset and :limit"))))
      (def f (file/open path :rb))
      (unless f (break (err (string "cannot open file: " path))))
      (def head (or (file/read f 4096) ""))
      (file/close f)
      (if (binary-content? head)
        (err (string "binary file (" (u/format-bytes sz) "): " path))
        (do
          (def content (or (u/read-file path) ""))
          (numbered-lines content (or (args :offset) 1) (or (args :limit) default-read-lines)
                          default-read-output-bytes))))))

(defn write-fn [args ctx]
  (def path (resolve-path ctx (args :path)))
  (def content (or (args :content) ""))
  (u/write-file path content)
  (string "wrote " (length content) " bytes to " path))

(defn- count-matches [needle hay]
  (if (empty? needle)
    0
    (do
      (var n 0)
      (var i 0)
      (while true
        (def j (string/find needle hay i))
        (if (nil? j) (break))
        (++ n)
        (set i (+ j (length needle)))
        (when (> n 10000) (break)))
      n)))

(defn- edit-peg [path content old new]
  (def ast (protect (parse old)))
  (if (not (ast 0))
    (err (string "invalid PEG pattern: " (ast 1)))
    (do
      (def pc (protect (peg/compile (ast 1))))
      (if (not (pc 0))
        (err (string "invalid PEG pattern: " (pc 1)))
        (do
          (def r (protect (peg/replace-all (pc 1) new content)))
          (if (not (r 0))
            (err (string "peg replace failed: " (r 1)))
            (do
              (def out (string (r 1)))
              (if (= out content)
                (err "PEG pattern matched nothing; file unchanged")
                (do
                  (u/write-file path out)
                  (string "peg-edited " path " -> " (length out) " bytes"))))))))))

(defn- edit-exact [path content old new all?]
  (def matches (count-matches old content))
  (case matches
    0 (err (string "text not found in " path
                   "; read the file and match it exactly, or use mode=peg"))
    1 (do
        (u/write-file path (string/replace old new content))
        (string "edited " path))
    (if all?
      (do
        (u/write-file path (string/replace-all old new content))
        (string "edited " path " (" matches " replacements)"))
      (err (string matches " matches in " path
                   "; add surrounding context to make it unique, or pass all=true")))))

(defn edit-fn [args ctx]
  (def path (resolve-path ctx (args :path)))
  (def content (u/read-file path))
  (def old (or (args :old) (args :old_string)))
  (def new (or (args :new) (args :new_string) ""))
  (cond
    (nil? content) (err (string "no such file: " path))
    (or (nil? old) (empty? old)) (err "edit needs non-empty :old (text or PEG pattern)")
    (= (or (args :mode) "exact") "peg") (edit-peg path content old new)
    :else (edit-exact path content old new (args :all))))

(defn- read-until-eof
  "Drain `pipe` until EOF or `deadline`. Reads are sliced to `slice` seconds so
  `cancelled?` can interrupt a command that would otherwise hold the REPL for
  its whole timeout (exit must not wait on a live child)."
  [pipe deadline &opt cancelled? slice]
  (def out (buffer/new 4096))
  (var timed-out false)
  (var cancelled false)
  (var running true)
  (def slice (or slice 0.1))
  (while running
    (when (and cancelled? (cancelled?))
      (set cancelled true)
      (set running false))
    (when running
      (def remaining (max 0.001 (- deadline (os/time))))
      (def r (protect (ev/read pipe 8192 nil (min remaining slice))))
      (cond
        (not (r 0)) (if (>= (os/time) deadline)
                      (do (set timed-out true) (set running false))
                      nil)
        (nil? (r 1)) (set running false)
        (when (< (length out) (* max-output 2))
          (buffer/push-string out (r 1))))))
  [(string out) timed-out cancelled])

(defn bash-fn [args ctx]
  (def cmd (args :command))
  (if (or (nil? cmd) (empty? cmd))
    (err "bash needs :command")
    (do
      (def cwd (if (args :cwd) (resolve-path ctx (args :cwd)) (base-dir ctx)))
      (def timeout (or (args :timeout) 120))
      (def full (string "cd " (u/sh-quote cwd) " && " cmd))
      (def p (protect (os/spawn ["/bin/sh" "-c" full] :p {:out :pipe :err :out})))
      (if (not (p 0))
        (err (string "spawn failed: " (p 1)))
        (do
          (def proc (p 1))
          (def procs (u/get-in ctx [:state :active-procs]))
          (when procs (put procs proc true))
          (def deadline (+ (os/time) timeout))
          (def [output timed-out cancelled]
            (read-until-eof (proc :out) deadline
                            (fn [] (u/get-in ctx [:state :cancelled]))))
          (when (or timed-out cancelled) (protect (os/proc-kill proc true)))
          (def code (protect (os/proc-wait proc)))
          (when procs (put procs proc nil))
          (def text
            (string (if timed-out "timed out\n" "")
                    "exit: " (if (code 0) (code 1) "?") "\n"
                    (clip output)))
          (cond
            cancelled (merge (err (string "cancelled\n" text)) {:cancelled true})
            timed-out (merge (err text) {:timeout true})
            text))))))

(defn- walk-files [path depth acc]
  (if (> depth 16)
    acc
    (do
      (def st (os/stat path :mode))
      (cond
        (nil? st) acc
        (= :file st) (do (array/push acc path) acc)
        (do
          (each name (sort (os/dir path))
            (unless (or (= "." name) (= ".." name)
                        (= ".git" name) (= "node_modules" name)
                        (= "target" name) (= ".ontrop" name)
                        (= ".build" name) (= "build" name))
              (walk-files (string path "/" name) (inc depth) acc)))
          acc)))))

(defn- grep-hit? [use-peg? matcher pat line ignore-case?]
  (if use-peg?
    (not (nil? (peg/match matcher line)))
    (if ignore-case?
      (not (nil? (string/find (string/ascii-lower pat) (string/ascii-lower line))))
      (not (nil? (string/find pat line))))))

(defn- grep-scan [files matcher use-peg? pat max-hits ignore-case?]
  (def buf (buffer/new 2048))
  (var hits 0)
  (each f files
    (when (and (< hits max-hits) (<= (or (os/stat f :size) 0) (* 2 1024 1024)))
      (def text (u/read-file f))
      (when (and text (not (binary-content? text)))
        (var ln 0)
        (each line (u/lines text)
          (++ ln)
          (when (and (< hits max-hits) (grep-hit? use-peg? matcher pat line ignore-case?))
            (++ hits)
            (buffer/push-string
             buf (string/format "%s:%d: %s\n" f ln (u/one-line line 220))))))))
  [(string buf) hits])

(defn grep-fn [args ctx]
  (def pat (args :pattern))
  (if (nil? pat)
    (err "grep needs :pattern")
    (do
      (def target (resolve-path ctx (or (args :path) ".")))
      (def max-hits (or (args :max) 80))
      (def mode (or (args :mode) (if (args :peg) "peg" "regex")))
      (def use-peg? (= mode "peg"))
      (def literal? (= mode "literal"))
      (def ic? (if (args :ignore-case) true false))
      (cond
        (and (not use-peg?) (u/shell-which "rg"))
        (do
          (def rg-args @["rg" "--no-heading" "--line-number" "--color" "never"
                         "--max-count" (string max-hits)])
          (when literal? (array/push rg-args "-F"))
          (when ic? (array/push rg-args "-i"))
          (when-let [g (args :glob)] (array/push rg-args "-g" (string g)))
          (array/push rg-args "--" pat target)
          (def p (protect (os/spawn rg-args :p {:out :pipe :err :out})))
          (if (not (p 0))
            (err (string "rg failed: " (p 1)))
            (do
              (def [out _] (read-until-eof ((p 1) :out) (+ (os/time) 30)))
              (os/proc-wait (p 1))
              (if (empty? (string/trim out))
                (string "no matches for " pat " in " target)
                (clip out)))))

        (and (= mode "regex") (u/shell-which "grep"))
        (do
          (def g-args @["grep" "-rnE" "--exclude-dir=.git" "--exclude-dir=build"
                        "--exclude-dir=.build" "--exclude-dir=node_modules"])
          (when ic? (array/push g-args "-i"))
          (array/push g-args "--" pat target)
          (def p (protect (os/spawn g-args :p {:out :pipe :err :out})))
          (if (not (p 0))
            (err (string "grep failed: " (p 1)))
            (do
              (def [out _] (read-until-eof ((p 1) :out) (+ (os/time) 30)))
              (os/proc-wait (p 1))
              (if (empty? (string/trim out))
                (string "no matches for " pat " in " target)
                (clip (string/join (slice (u/lines out) 0 (min max-hits (length (u/lines out)))) "\n"))))))

        :else
        (do
          (def compiled
            (if use-peg?
              (protect (peg/compile (parse (string "(any (choice (capture " pat ") 1))"))))
              [true nil]))
          (if (and use-peg? (not (compiled 0)))
            (err (string "bad PEG pattern: " (compiled 1)))
            (do
              (def matcher (if use-peg? (compiled 1) nil))
              (def files (if (= :file (os/stat target :mode)) @[target] (walk-files target 0 @[])))
              (def [text hits] (grep-scan files matcher use-peg? pat max-hits ic?))
              (if (= hits 0)
                (string "no matches for " (if use-peg? "PEG " "") pat " in " target)
                (clip text)))))))))

(defn glob-fn [args ctx]
  (def pat (or (args :pattern) ""))
  (def target (resolve-path ctx (or (args :path) ".")))
  (def files (walk-files target 0 @[]))
  (def hits
    (if (empty? pat)
      files
      (do
        (def clean-pat (string/replace-all "*" "" pat))
        (filter |(string/find clean-pat $) files))))
  (def max-hits (or (args :max) 200))
  (if (empty? hits)
    (string "no files matching " pat " in " target)
    (clip (string/join (slice hits 0 (min max-hits (length hits))) "\n"))))

(defn sandbox-caps
  "Capabilities bound inside `eval`. Dynamically binds ALL mounted tools (routing
  through :tool/exec) so newly evolved tools are immediately callable."
  [ctx]
  (defn call-tool [tool-name args]
    (def res (core/dispatch ctx :tool/exec {:call {:name tool-name :arguments args}}))
    (if (res :is-error)
      (error (string "tool error: " (res :content)))
      (res :content)))
  (def caps
    @{"ctx" ctx
      "source" (fn [&opt path]
                 (if path (sources/read path) (sources/list-files)))
      "sources" sources/list-files
      "find-source" sources/find
      "mods/list" mods/list-mods
      "mods/load!" (fn [n &opt fp] (mods/load-mod! ctx n fp))
      "mods/save!" (fn [n src &opt opts] (mods/save-mod! ctx n src opts))
      "mods/unload!" mods/unload-mod!
      "mods/disable!" mods/disable-mod!
      "mods/rollback!" (fn [n] (mods/rollback-mod! ctx n))
      "snap/take" snap/take
      "snap/load" snap/load
      "snap/resume" snap/resume
      "snap/list-snapshots" snap/list-snapshots
      "snap/describe" snap/describe
      "env/eval-source" env/eval-source
      "session/messages" session/messages
      "session/tree" session/tree
      "session/usage-totals" session/usage-totals
      "session/tool-calls" session/tool-calls
      "session/list-sessions" session/list-sessions
      "session/load-session" session/load-session
      "session/fork" session/fork
      "session/rewind" session/rewind
      "tool" (fn [name &opt args] (call-tool (string name) (or args @{})))})

  (each name (core/reg/keys ctx :tools)
    (when (and (not= "eval" name) (not= "source" name))
      (put caps name (fn [&opt args] (call-tool name (or args @{}))))))

  (put caps "read" (fn [x &opt offset limit]
                     (if (or (table? x) (struct? x))
                       (call-tool "read" x)
                       (call-tool "read" {:path x :offset offset :limit limit}))))
  (put caps "write" (fn [x &opt content]
                      (if (or (table? x) (struct? x))
                        (call-tool "write" x)
                        (call-tool "write" {:path x :content content}))))
  (put caps "edit" (fn [x &opt old new all]
                     (if (or (table? x) (struct? x))
                       (call-tool "edit" x)
                       (call-tool "edit" {:path x :old old :new new :all all}))))
  (put caps "bash" (fn [x &opt timeout]
                     (if (or (table? x) (struct? x))
                       (call-tool "bash" x)
                       (call-tool "bash" {:command x :timeout timeout}))))
  (put caps "grep" (fn [x &opt path mode]
                     (if (or (table? x) (struct? x))
                       (call-tool "grep" x)
                       (call-tool "grep" {:pattern x :path path :mode mode}))))
  (put caps "glob" (fn [x &opt path]
                     (if (or (table? x) (struct? x))
                       (call-tool "glob" x)
                       (call-tool "glob" {:pattern x :path path}))))
  caps)

(defn eval-fn [args ctx]
  (def code (args :code))
  (if (or (nil? code) (empty? code))
    (err "eval needs :code")
    (do
      (def caps (merge (core/fn-bindings) (sandbox-caps ctx) (or (u/get-in ctx [:state :sandbox-caps]) @{})))
      (def restricted (if (u/get-in ctx [:config :sandbox]) true false))
      (def res (sandbox/eval-code code {:caps caps :restricted restricted}))
      (def text (sandbox/format-result res))
      (if (res :error) (merge (err text) {:sandbox-error true}) text))))

(defn core-tools []
  [{:name "read"
    :description "Read a text file (or list a directory). Returns one contiguous numbered window and the next offset; binary files are rejected."
    :parameters {:type "object"
                 :properties {:path {:type "string"}
                              :offset {:type "integer"}
                              :limit {:type "integer"}}
                 :required @["path"]}
    :fn read-fn}
   {:name "write"
    :description "Create or overwrite a file with the given content."
    :parameters {:type "object"
                 :properties {:path {:type "string"}
                              :content {:type "string"}}
                 :required @["path" "content"]}
    :fn write-fn}
   {:name "edit"
    :description "Replace text in a file (exact or PEG mode)."
    :parameters {:type "object"
                 :properties {:path {:type "string"}
                              :old {:type "string"}
                              :new {:type "string"}
                              :all {:type "boolean"}
                              :mode {:type "string" :enum @["exact" "peg"]}}
                 :required @["path" "old" "new"]}
    :fn edit-fn}
   {:name "bash"
    :description "Run a shell command in the workspace (builds, tests, git, external CLIs). Prefer read, grep, glob, or source over bash for ls/cat/sed/grep."
    :parameters {:type "object"
                 :properties {:command {:type "string"}
                              :cwd {:type "string"}
                              :timeout {:type "integer"}}
                 :required @["command"]}
    :fn bash-fn}
   {:name "grep"
    :description "Search files for a regex (default), literal string, or Janet PEG pattern."
    :parameters {:type "object"
                 :properties {:pattern {:type "string"}
                              :path {:type "string"}
                              :mode {:type "string" :enum @["regex" "literal" "peg"]}
                              :ignore-case {:type "boolean"}
                              :glob {:type "string"}
                              :max {:type "integer"}}
                 :required @["pattern"]}
    :fn grep-fn}
   {:name "glob"
    :description "Find files in the workspace matching a path/extension pattern."
    :parameters {:type "object"
                 :properties {:pattern {:type "string"}
                              :path {:type "string"}
                              :max {:type "integer"}}
                 :required @["pattern"]}
    :fn glob-fn}
   {:name "eval"
    :description "Evaluate full Janet code with ctx, all mounted tools, source/find-source, and sub-query bound."
    :parameters {:type "object"
                 :properties {:code {:type "string"}
                              :intent {:type "string"}}
                 :required @["code"]}
    :fn eval-fn}
   {:name "source"
    :description "Inspect ontrop's own embedded source ({} lists paths, {bundle: \"kernel|core|repl|frontends|all\"} reads a whole subsystem in 1 call, {paths: [...]} reads multiple files, {symbol} searches, {path, offset, limit} reads one file)."
    :parameters {:type "object"
                 :properties {:bundle {:type "string"
                                       :enum @["kernel" "core" "repl" "frontends" "providers" "all"]}
                              :paths {:type "array" :items {:type "string"}}
                              :path {:type "string"}
                              :symbol {:type "string"}
                              :offset {:type "integer"}
                              :limit {:type "integer"}}
                 :required @[]}
    :fn (fn [args ctx]
          (cond
            (and (args :bundle) (not (empty? (string (args :bundle)))))
            (sources/read-bundle (args :bundle))
            (and (args :paths) (not (empty? (args :paths))))
            (sources/read-many (args :paths))
            (and (args :symbol) (not (empty? (args :symbol))))
            (sources/find (args :symbol) (args :limit))
            (and (args :path) (not (empty? (args :path))))
            (let [raw (sources/read (args :path))
                  ls (u/lines raw)
                  total (length ls)
                  off (max 1 (or (args :offset) 1))
                  lim (max 1 (or (args :limit) default-read-lines))]
              (if (or (args :offset) (args :limit))
                (let [start (min (dec off) total)
                      end (min total (+ start lim))
                      out @[""]]
                  (for i start end
                    (array/push out (string/format "%6d| %s" (inc i) (ls i))))
                  (string (string/format ";; %s (lines %d-%d of %d)\n" (args :path) (inc start) end total)
                          (string/join (slice out 1) "\n")))
                (string ";; " (args :path) "\n" raw)))
            :else
            (do
              (def fs (sources/list-files))
              (string "ontrop source tree (" (length fs) " files):\n"
                      (string/join (slice fs 0 (min 80 (length fs))) "\n")))))}])

(defn- normalize-result [r]
  (cond
    (nil? r) @{:content "" :is-error false}
    (string? r) @{:content r :is-error false}
    (buffer? r) @{:content (string r) :is-error false}
    (or (table? r) (struct? r)) @{:content (string (or (r :content) ""))
                                  :is-error (if (r :is-error) true false)}
    @{:content (string/format "%j" r) :is-error false}))

(defn- clip-out [ctx s]
  (u/truncate (string s) (or (u/get-in ctx [:config :tool-output-limit]) 40000) "tool output truncated"))

(defn- emit-ui [ctx tag payload]
  (when (core/handled? ctx tag)
    (core/dispatch ctx tag payload)))

(defn- handle-tool [payload next ctx]
  (def call (payload :call))
  (def name (string (call :name)))
  (def parse-err (call :parse-error))
  (def raw-args (call :arguments))
  (def parsed-args
    (cond
      (table? raw-args) raw-args
      (struct? raw-args) (struct/to-table raw-args)
      (string? raw-args) (let [r (protect (json/decode raw-args))] (if (r 0) (r 1) @{}))
      @{}))
  (def args (u/keywordize parsed-args))
  (emit-ui ctx :ui/tool-start {:name name :arguments args})
  (def deny (or (u/get-in ctx [:config :deny-tools]) @[]))
  (def result
    (cond
      parse-err
      @{:content (string "invalid JSON arguments for tool " name ": " parse-err) :is-error true}

      (some |(= (string $) name) deny)
      @{:content (string "tool " name " is denied by policy") :is-error true}

      (nil? (core/reg/get ctx :tools name))
      @{:content (string "unknown tool " name ". Available: "
                         (string/join (core/reg/keys ctx :tools) ", "))
        :is-error true}

      (do
        (def t (core/reg/get ctx :tools name))
        (def r (protect ((t :fn) args ctx)))
        (if (r 0)
          (normalize-result (r 1))
          @{:content (string "tool error: " (r 1)) :is-error true}))))
  (put result :content (clip-out ctx (result :content)))
  (emit-ui ctx :ui/tool-end {:name name :result result})
  result)

(defn- sub-query [ctx q &opt opts]
  (def opts (or opts @{}))
  (def cfg (ctx :config))
  (when (= false (cfg :rlm)) (error "RLM is disabled (:rlm false)"))
  (def budget (or (cfg :rlm-budget) 100000))
  (def used (or (u/get-in ctx [:state :rlm-tokens]) 0))
  (when (>= used budget) (error (string "RLM budget exhausted (" used "/" budget ")")))
  (def r
    (core/dispatch ctx :llm/complete
                {:messages @[{:role :system
                              :content "You are a focused sub-query. Return only the requested result."}
                             {:role :user :content (string q)}]
                 :max-tokens (min 8192 (or (opts :max-tokens) 4096))
                 :effort :off
                 :tools @[]}))
  (def usage (or (r :usage) @{}))
  (put (ctx :state) :rlm-tokens
       (+ used (or (usage :in) 0) (or (usage :out) 0)))
  (or (r :content) ""))

(defn init! [ctx]
  (each t (core-tools)
    (core/reg/add! ctx :tools t (string (t :name))))
  (put (ctx :state) :sandbox-caps @{"sub-query" (fn [q &opt opts] (sub-query ctx q opts))})
  (core/handle ctx :tool/exec handle-tool)
  nil)
