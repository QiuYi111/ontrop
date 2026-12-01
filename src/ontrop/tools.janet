# tools.janet -- the five native primitives: read, write, edit, bash, eval.
#
# Every tool is (fn [args ctx] -> string | {:content :is-error}) and is
# registered as a plugin. Nothing in the loop knows these exist.

(import ./util :as u)
(import ./sources :as sources)
(import ./sandbox :as sandbox)

(def default-read-lines 2000)
(def max-line-width 2000)
(def max-output 40000)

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

(defn- numbered-lines [content start limit]
  (def all (u/lines content))
  (def n (length all))
  (def from (max 1 start))
  (def to (min n (+ from limit -1)))
  (if (< n from)
    (string "file has " n " lines; offset " from " is past the end")
    (do
      (def buf (buffer/new 4096))
      (buffer/push-string buf (string "lines " from "-" to " of " n "\n"))
      (for i (dec from) to
        (def line (all i))
        (buffer/push-string
         buf
         (string/format "%6d| %s\n" (inc i) (u/one-line line max-line-width))))
      (clip (string buf)))))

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
      (def content (or (u/read-file path) ""))
      (numbered-lines content (or (args :offset) 1) (or (args :limit) default-read-lines)))))

(defn write-fn [args ctx]
  (def path (resolve-path ctx (args :path)))
  (def content (or (args :content) ""))
  (u/write-file path content)
  (string "wrote " (length content) " bytes to " path))

(defn- count-matches [needle hay]
  (var n 0)
  (var i 0)
  (while true
    (def j (string/find needle hay i))
    (if (nil? j) (break))
    (++ n)
    (set i (+ j (max 1 (length needle))))
    (when (> n 10000) (break)))
  n)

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
    (nil? old) (err "edit needs :old (text or PEG pattern)")
    (= (or (args :mode) "exact") "peg") (edit-peg path content old new)
    :else (edit-exact path content old new (args :all))))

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
      (do
        (buffer/push-string out (r 1))
        (when (> (length out) (* max-output 2)) (set running false)))))
  [(string out) timed-out])

(defn bash-fn [args ctx]
  (def cmd (args :command))
  (cond
    (or (nil? cmd) (empty? cmd)) (err "bash needs :command")
    :else
    (do
      (def cwd (if (args :cwd) (resolve-path ctx (args :cwd)) (base-dir ctx)))
      (def timeout (or (args :timeout) 120))
      (def full (string "cd " (u/sh-quote cwd) " && " cmd))
      (def p (protect (os/spawn ["/bin/sh" "-c" full] :p {:out :pipe :err :out})))
      (cond
        (not (p 0)) (err (string "spawn failed: " (p 1)))
        :else
        (do
          (def proc (p 1))
          (def deadline (+ (os/time) timeout))
          (def [output timed-out] (read-until-eof (proc :out) deadline))
          (when timed-out (protect (os/proc-kill proc true)))
          (def code (protect (os/proc-wait proc)))
          (def text
            (string (if timed-out "timed out\n" "")
                    "exit: " (if (code 0) (code 1) "?") "\n"
                    (clip output)))
          (if timed-out
            (merge (err text) {:timeout true})
            text))))))

(defn- walk-files [path depth acc]
  (if (> depth 6)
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
                        (= "target" name) (= ".ontrop" name))
              (walk-files (string path "/" name) (inc depth) acc)))
          acc)))))

(defn- grep-hit? [use-peg? matcher pat line]
  (if use-peg?
    (not (nil? (peg/match matcher line)))
    (not (nil? (string/find pat line)))))

(defn- grep-scan [files matcher use-peg? pat max-hits]
  (def buf (buffer/new 2048))
  (var hits 0)
  (each f files
    (when (< hits max-hits)
      (def text (u/read-file f))
      (when text
        (var ln 0)
        (each line (u/lines text)
          (++ ln)
          (when (and (< hits max-hits) (grep-hit? use-peg? matcher pat line))
            (++ hits)
            (buffer/push-string
             buf (string/format "%s:%d: %s\n" f ln (u/one-line line 220))))))))
  [(string buf) hits])

(defn grep-fn [args ctx]
  (def pat (args :pattern))
  (cond
    (nil? pat) (err "grep needs :pattern")
    :else
    (do
      (def target (resolve-path ctx (or (args :path) ".")))
      (def max-hits (or (args :max) 80))
      (def use-peg? (or (= (args :mode) "peg") (args :peg)))
      (def compiled
        (if use-peg?
          (protect (peg/compile
                    (parse (string "(any (choice (capture " pat ") 1))"))))
          [true nil]))
      (cond
        (and use-peg? (not (compiled 0)))
        (err (string "bad PEG pattern: " (compiled 1)))
        :else
        (do
          (def matcher (if use-peg? (compiled 1) nil))
          (def files (if (= :file (os/stat target :mode)) @[target] (walk-files target 0 @[])))
          (def [text hits] (grep-scan files matcher use-peg? pat max-hits))
          (if (= hits 0)
            (string "no matches for " (if use-peg? "PEG " "") pat " in " target)
            (clip text)))))))

(defn eval-fn [args ctx]
  (def code (args :code))
  (if (or (nil? code) (empty? code))
    (err "eval needs :code")
    (do
      (def caps (or (u/get-in ctx [:state :sandbox-caps]) @{}))
      (def res (sandbox/eval-code code {:caps caps}))
      (def text (sandbox/format-result res))
      (if (res :error) (merge (err text) {:sandbox-error true}) text))))

# ---------------------------------------------------------------------------
# tool specs

(defn read-tool []
  {:name "read"
   :description "Read a text file (or list a directory). Lines are numbered. Use offset/limit for big files."
   :parameters {:type "object"
                :properties {:path {:type "string" :description "file path, absolute or relative to cwd"}
                             :offset {:type "integer" :description "1-based first line (default 1)"}
                             :limit {:type "integer" :description "max lines (default 2000)"}}
                :required @["path"]}
   :fn read-fn})

(defn write-tool []
  {:name "write"
   :description "Create or overwrite a file with the given content. Parent directories are created."
   :parameters {:type "object"
                :properties {:path {:type "string"}
                             :content {:type "string" :description "full file content"}}
                :required @["path" "content"]}
   :fn write-fn})

(defn edit-tool []
  {:name "edit"
   :description "Replace text in a file. mode=exact (default) requires :old to be unique unless :all is true. mode=peg replaces every PEG match of :old with :new."
   :parameters {:type "object"
                :properties {:path {:type "string"}
                             :old {:type "string" :description "exact text (or PEG pattern when mode=peg)"}
                             :new {:type "string" :description "replacement"}
                             :all {:type "boolean" :description "replace every occurrence (exact mode)"}
                             :mode {:type "string" :enum @["exact" "peg"]}}
                :required @["path" "old" "new"]}
   :fn edit-fn})

(defn bash-tool []
  {:name "bash"
   :description "Run a shell command in the workspace and return combined stdout/stderr with the exit code."
   :parameters {:type "object"
                :properties {:command {:type "string"}
                             :cwd {:type "string"}
                             :timeout {:type "integer" :description "seconds (default 120)"}
                             :description {:type "string" :description "short intent, for the transcript"}}
                :required @["command"]}
   :fn bash-fn})

(defn grep-tool []
  {:name "grep"
   :description "Search files for a literal string or a PEG pattern; returns path:line: text. Much cheaper than reading whole files."
   :parameters {:type "object"
                :properties {:pattern {:type "string"}
                             :path {:type "string" :description "file or directory (default .)"}
                             :mode {:type "string" :enum @["literal" "peg"]}
                             :max {:type "integer" :description "max hits (default 80)"}}
                :required @["pattern"]}
   :fn grep-fn})

(defn eval-tool []
  {:name "eval"
   :description "Evaluate Janet code in a capability-scoped sandbox and return printed output plus the value. Use it to batch reads/searches or to compute, instead of many tool round-trips. Granted capabilities are bound as functions: read, write, edit, bash, grep."
   :parameters {:type "object"
                :properties {:code {:type "string" :description "Janet source"}
                             :intent {:type "string" :description "what the code computes"}}
                :required @["code"]}
   :fn eval-fn})

(defn source-tool []
  {:name "source"
   :description "Read ontrop's own installed source tree. Use {path: \"src/ontrop/harness.janet\"} for a file, {symbol: \"add-tool\"} to locate definitions, or no args to list files. This is the real code shipped with the binary, not a guess."
   :parameters {:type "object"
                :properties {:path {:type "string" :description "path under src/, e.g. src/ontrop/loop.janet"}
                             :symbol {:type "string" :description "symbol or text to search for"}
                             :limit {:type "number"}}
                :required @[]}
   :fn (fn [args ctx]
         (cond
           (and (args :symbol) (not (empty? (args :symbol))))
           (sources/find (args :symbol) (args :limit))
           (and (args :path) (not (empty? (args :path))))
           (string ";; " (args :path) "\n" (sources/read (args :path)))
           :else
           (do
             (def fs (sources/list-files))
             (string "ontrop source tree (" (length fs) " files):\n"
                     (string/join (slice fs 0 (min 80 (length fs))) "\n")))))})

(defn core-tools []
  [(read-tool) (write-tool) (edit-tool) (bash-tool) (grep-tool) (eval-tool) (source-tool)])

(defn sandbox-caps
  "Capabilities granted to sandboxed code. Wrapped so each call is a normal
  tool call with its own policy and truncation."
  [ctx]
  (defn call [tool-name args]
    (def t (get (ctx :tools) tool-name))
    (if (nil? t)
      (string "tool " tool-name " is not available")
      (do
        (def r (protect ((t :fn) args ctx)))
        (if (r 0)
          (let [v (r 1)]
            (if (table? v)
              (if (v :is-error)
                (error (string "tool error: " (v :content)))
                (v :content))
              (string v)))
          (error (string "tool failed: " (r 1)))))))
  @{"source" (fn [path] (sources/read path))
    "read" (fn [path &opt offset limit]
             (call "read" {:path path :offset offset :limit limit}))
    "write" (fn [path content] (call "write" {:path path :content content}))
    "edit" (fn [path old new &opt all]
             (call "edit" {:path path :old old :new new :all all}))
    "bash" (fn [command &opt timeout]
             (call "bash" {:command command :timeout timeout}))
    "grep" (fn [pattern &opt path mode]
             (call "grep" {:pattern pattern :path path :mode mode}))})
