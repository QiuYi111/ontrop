# context.janet -- system prompt assembly, token budgeting, compaction.
#
# Janet keeps string literals multi-line in source but drops the newlines, so
# every multi-line block below is written as an explicit line list joined with
# "\n". Prompts are data: each section is a function, so a plugin (or the
# evolution engine) can patch one section without touching the rest.

(import ./util :as u)

(def default-sections
  [:identity :environment :tools :janet :workflow :sandbox :source :session])

(defn- block [lines]
  (string/join lines "\n"))

(defn identity-section [ctx]
  (block
   ["You are ontrop, a minimal self-evolving coding agent written in Janet (a modern Lisp)."
    "You run as a fiber inside a Micro-Cordis harness: every capability you have is a plugin,"
    "including the tool dispatcher, the model client and this prompt."
    "Your own source is data, so you can read, rewrite, admit and hot-swap it."]))

(defn environment-section [ctx]
  (block
   ["Environment"
    (string "- working directory: " (os/cwd))
    (string "- platform: " (os/which) " (" (os/arch) ")")
    (string "- date: " (u/iso-time))
    (string "- session: " (u/get-in ctx [:session :id] "none"))
    (if-let [m (u/get-in ctx [:session :file])]
      (string "- log: " m)
      "- log: (in memory)")]))

(defn tools-section [ctx]
  (def names (sort (keys (ctx :tools))))
  (block
   (array/concat
    @["Tools"]
    (if (empty? names)
      @["- (none mounted)"]
      (map (fn [n]
             (def t (get (ctx :tools) n))
             (string "- " n ": " (u/one-line (or (t :description) "") 200)))
           names)))))

(defn janet-section [ctx]
  (block
   ["Janet notes"
    "- Janet is a Lisp: code is data. (parse \"(+ 1 2)\") -> @['+ 1 2]."
    "- Truthy values are everything except nil and false."
    "- Tables: @{:key value}, access (t :key), update (put t :key v)."
    "- Arrays: @[1 2 3]; append with (array/push a v)."
    "- Strings are UTF-8 byte arrays; (string/format \"%j\" x) prints JDN."
    "- Variables are immutable by default: (def x 1); use (var y 1) and (set y 2)."
    "- Functions: (defn name [args] body); macros with defmacro."
    "- Errors: (error \"msg\"), catch with (try f ([e] ...)) or (protect f)."
    "- The eval tool runs code in a capability-scoped env; use it to batch work."]))

(defn workflow-section [ctx]
  (block
   ["Workflow"
    "1. Read before you write: inspect the real file instead of assuming."
    "2. Prefer small, reversible steps; explain non-obvious edits."
    "3. When a task is self-contained, batch it into one eval expression instead of many tool round-trips."
    "4. Verify: run tests or the program after changing code."
    "5. Keep answers short; show the evidence (paths, command output, diffs)."]))

(defn sandbox-section [ctx]
  (block
   ["Sandbox"
    "The eval tool executes Janet inside an environment that only exposes pure data functions"
    "plus the tools this session allows. There is no os/, file/ or ffi access there."
    "Ask for a capability by calling the tool you need instead."]))

(defn source-section [ctx]
  (block
   ["Source access"
    "The real ontrop source ships with the binary. Before proposing or editing a plugin, read it:"
    "- source tool: {path: \"src/ontrop/harness.janet\"} or {symbol: \"add-tool\"}"
    "- live: , (source \"src/ontrop/evolve.janet\"), , (find-source \"add-tool\")"
    "Do not guess at harness APIs when the code is installed and readable."]))

(defn session-section [ctx]
  (when-let [sess (ctx :session)]
    (block
     ["Session state"
      (string "- " (length (u/get-in sess [:events] @[])) " events; head " (u/get-in sess [:head]))])))

(defn section-text [ctx name]
  (case name
    :identity (identity-section ctx)
    :environment (environment-section ctx)
    :tools (tools-section ctx)
    :janet (janet-section ctx)
    :workflow (workflow-section ctx)
    :sandbox (sandbox-section ctx)
    :source (source-section ctx)
    :session (session-section ctx)
    (if (string? name) name "")))

(defn system-prompt [ctx]
  (def sections (or (u/get-in ctx [:config :prompt-sections]) default-sections))
  (def extra (u/get-in ctx [:config :prompt-extra]))
  (def parts @[])
  (each s sections
    (def text (section-text ctx s))
    (when (and text (not (empty? text))) (array/push parts text)))
  (when extra (array/push parts extra))
  (string/join parts "\n\n"))

(defn estimate [messages]
  (var n 0)
  (each m messages
    (set n (+ n 8 (u/token-estimate (or (m :content) ""))))
    (each tc (or (m :tool-calls) @[])
      (set n (+ n (u/token-estimate (string/format "%j" tc))))))
  n)

(defn truncate-compact
  "Deterministic, model-free compaction. Keeps system messages and the most
  recent turns, replaces the middle with a summary of what happened."
  [messages budget]
  (if (<= (estimate messages) budget)
    messages
    (do
      (def head @[])
      (each m messages
        (when (= :system (m :role)) (array/push head m)))
      (def keep-n 8)
      (def n (length messages))
      (def start (max 0 (- n keep-n)))
      (def kept (slice messages start))
      (def dropped-count (- n start))
      (def files @[])
      (def tools @{})
      (each m (slice messages 0 start)
        (when (= :tool (m :role))
          (put tools (m :name) true))
        (when (= :assistant (m :role))
          (each tc (or (m :tool-calls) @[])
            (when (and (= "read" (tc :name)) (tc :arguments))
              (array/push files ((tc :arguments) :path))))))
      (def summary
        (block
         [(string "[compacted " dropped-count " earlier messages]")
          (string "Tools used: "
                  (if (empty? tools) "none" (string/join (sort (keys tools)) ", ")))
          (string "Files touched: "
                  (if (empty? files) "unknown" (string/join (slice files 0 (min 20 (length files))) ", ")))
          "Continue from the most recent messages."]))
      (array/concat head @[{:role :system :content summary}] kept))))

(defn needs-compaction? [ctx messages]
  (def budget (or (u/get-in ctx [:config :context-budget]) 48000))
  (> (estimate messages) budget))
