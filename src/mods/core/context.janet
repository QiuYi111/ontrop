
(import ../../kernel/util :as u)
(import ../../kernel/core :as core)
(import ../../kernel/mods :as mods)
(import ../../kernel/sources :as sources)
(import ./config :as config)
(import ./session :as session)

(setdyn :ontrop/ns "context")

(defn- block [lines]
  (string/join lines "\n"))

(defn- git-branch []
  (when-let [head (u/read-file (string (os/cwd) "/.git/HEAD"))]
    (def t (string/trim head))
    (if (string/has-prefix? "ref: refs/heads/" t)
      (string/slice t 16)
      (u/one-line t 12))))

(defn- iso-day [&opt t]
  (def d (os/date (or t (os/time))))
  (string/format "%04d-%02d-%02d" (d :year) (inc (d :month)) (d :month-day)))

(defn identity-section [_ctx]
  (block
   ["You are ontrop, a live-hackable Janet Lisp agent harness."
    "REPL prefixes: plain text (chat/steer), /cmd (commands), ,expr (live Janet eval via :live/eval), !cmd (shell)."
    "Inspect ontrop's own runtime via `mods`, `source`, or `(describe ctx)`; these describe ontrop itself, not the user's repository. Activate built-in or external skills via `skill` before guessing."
    "Batch independent read-only calls (read, grep, glob, source) into one response; keep dependent or mutating calls in separate steps."]))

(defn environment-section [ctx]
  (def br (git-branch))
  (def active-mods (map |($ :name) (filter |($ :active) (mods/list-mods))))
  (block
   (filter |(not (nil? $))
           ["Environment"
            (string "- working directory: " (os/cwd))
            (when br (string "- git branch: " br))
            (string "- platform: " (os/which) " (" (os/arch) ")")
            (string "- date: " (iso-day))
            (string "- session: " (u/get-in ctx [:session :id] "none"))
            (if-let [m (u/get-in ctx [:session :file])]
              (string "- log: " m)
              "- log: (in memory)")
            (when (not (empty? active-mods))
              (string "- active mods: " (string/join active-mods ", ")))])))

(defn compile-sections [ctx]
  (def filter-names (u/get-in ctx [:config :prompt-sections]))
  (def all (core/reg/list ctx :prompt/sections))
  (def static-secs @[])
  (def dynamic-secs @[])
  (each sec all
    (when (or (nil? filter-names) (some |(= $ (sec :name)) filter-names))
      (if (= :dynamic (sec :layer))
        (array/push dynamic-secs sec)
        (array/push static-secs sec))))
  (defn render-list [secs]
    (def out @[])
    (each sec (sort-by |($ :order) secs)
      (def text ((sec :fn) ctx))
      (when (and text (not (empty? text)))
        (array/push out text)))
    out)
  (def static-parts (render-list static-secs))
  (def dynamic-parts (render-list dynamic-secs))
  (def all-parts (array/concat @[] static-parts dynamic-parts))
  (when-let [extra (u/get-in ctx [:config :prompt-extra])]
    (array/push all-parts extra))
  {:static static-parts
   :dynamic dynamic-parts
   :static-text (string/join static-parts "\n\n")
   :dynamic-text (string/join dynamic-parts "\n\n")
   :text (string/join all-parts "\n\n")})

(defn system-prompt [ctx]
  ((compile-sections ctx) :text))

(defn tool-specs-for [ctx]
  (def out @[])
  (each t (core/reg/list ctx :tools)
    (array/push out {:name (string (t :name))
                     :description (or (t :description) "")
                     :parameters (or (t :parameters) @{:type "object" :properties @{}})}))
  (sort-by |($ :name) out))

(defn estimate [messages]
  (var n 0)
  (each m messages
    (set n (+ n 8 (u/token-estimate (or (m :content) ""))))
    (each tc (or (m :tool-calls) @[])
      (set n (+ n (u/token-estimate (string/format "%j" tc))))))
  n)

(defn current-tokens [ctx]
  (def sess (ctx :session))
  (def msgs (if sess (session/messages sess) @[]))
  (def last-in (u/get-in ctx [:state :last-usage-in]))
  (def last-id (or (u/get-in ctx [:state :last-usage-event-id]) 0))
  (if last-in
    (do
      (var delta 0)
      (each ev (or (and sess (sess :events)) @[])
        (when (> (or (ev :id) 0) last-id)
          (+= delta 8 (u/token-estimate (or (ev :content) "")))))
      (+ last-in delta))
    (estimate msgs)))

(defn needs-compaction? [ctx &opt _messages]
  (def budget (config/effective-context-budget (ctx :config) ctx))
  (> (current-tokens ctx) budget))

(defn- safe-compact-cutoff [sess keep-n]
  (def msg-evs
    (filter (fn [ev]
              (and (some |(= (ev :type) $) @[:user :assistant :tool])
                   (> (or (ev :id) 0) 0)))
            (or (sess :events) @[])))
  (var prev-cut 0)
  (each ev (or (sess :events) @[])
    (when (= :compaction (ev :type))
      (set prev-cut (or (ev :covers) 0))))
  (def active (filter |(> ($ :id) prev-cut) msg-evs))
  (def n (length active))
  (if (<= n keep-n)
    nil
    (do
      (var cut-idx (- n keep-n))
      (while (and (> cut-idx 0) (= :tool ((active cut-idx) :type)))
        (-- cut-idx))
      (if (<= cut-idx 0)
        nil
        ((active (dec cut-idx)) :id)))))

(defn- deterministic-summary [sess cutoff]
  (def tools @{})
  (def files @[])
  (var dropped 0)
  (each ev (or (sess :events) @[])
    (when (and (<= (or (ev :id) 0) cutoff)
               (some |(= (ev :type) $) @[:user :assistant :tool]))
      (++ dropped)
      (when (= :tool (ev :type))
        (put tools (ev :name) true))
      (when (= :assistant (ev :type))
        (each tc (or (ev :tool-calls) @[])
          (when (and (= "read" (tc :name)) (tc :arguments))
            (array/push files ((tc :arguments) :path)))))))
  (block
   [(string "[compacted " dropped " earlier messages]")
    (string "Tools used: " (if (empty? tools) "none" (string/join (sort (keys tools)) ", ")))
    (string "Files touched: " (if (empty? files) "none"
                                (string/join (slice files 0 (min 20 (length files))) ", ")))
    "Continue from the most recent messages."]))

(defn- handle-build [payload next ctx]
  (def sess (ctx :session))
  (def sys (system-prompt ctx))
  (def messages @[{:role :system :content sys}])
  (when sess
    (array/concat messages (session/messages sess)))
  {:messages messages
   :tools (tool-specs-for ctx)
   :system sys})

(defn compact! [ctx &opt opts]
  (def opts (or opts @{}))
  (def sess (ctx :session))
  (def messages (session/messages sess))
  (if (and (not (opts :force)) (not (needs-compaction? ctx messages)))
    messages
    (do
      (def keep-n (if (opts :force)
                    (min 4 (or (u/get-in ctx [:config :compact-keep]) 8))
                    (or (u/get-in ctx [:config :compact-keep]) 8)))
      (def cutoff (safe-compact-cutoff sess keep-n))
      (if (nil? cutoff)
        messages
        (do
          (def transcript-buf (buffer/new 1024))
          (each ev (or (sess :events) @[])
            (when (<= (or (ev :id) 0) cutoff)
              (case (ev :type)
                :user (buffer/push-string transcript-buf (string "[user]\n" (or (ev :content) "") "\n"))
                :assistant (buffer/push-string transcript-buf (string "[assistant]\n" (or (ev :content) "") "\n"))
                :tool (buffer/push-string transcript-buf (string "[tool " (ev :name) "]\n" (u/one-line (or (ev :content) "") 300) "\n"))
                nil)))
          (def summary
            (try
              (do
                (def resp
                  (core/dispatch ctx :llm/complete
                                 {:messages
                                  @[{:role :system
                                     :content "You compress agent transcripts. Keep decisions, file paths, command results and open tasks. Be terse."}
                                    {:role :user
                                     :content (string "Summarize this transcript:\n\n"
                                                      (u/truncate (string transcript-buf) 60000 "transcript"))}]
                                  :max-tokens 4096
                                  :temperature 0.2
                                  :effort :off
                                  :tools @[]}))
                (string/trim (or (resp :content) "")))
              ([e] "")))
          (def final-sum (if (empty? summary) (deterministic-summary sess cutoff) summary))
          (session/append! sess :compaction {:summary final-sum
                                             :covers cutoff
                                             :tokens (u/token-estimate final-sum)})
          (put (ctx :state) :last-usage-in nil)
          (put (ctx :state) :last-usage-event-id nil)
          (when (core/handled? ctx :ui/info)
            (core/dispatch ctx :ui/info {:message (string "compacted conversation (" (u/token-estimate final-sum) " token summary)")}))
          (session/messages sess))))))

(defn source-bundles-section [ctx]
  (when-let [bs (u/get-in ctx [:config :prompt-source-bundles])]
    (when (not (empty? bs))
      (string "Embedded ontrop source bundles\n\n"
              (string/join (map sources/read-bundle bs) "\n\n")))))

(defn init! [ctx]
  (each [name f order layer]
    [[:identity identity-section 10 :static]
     [:source-bundles source-bundles-section 18 :static]
     [:environment environment-section 90 :dynamic]]
    (core/reg/add! ctx :prompt/sections {:name name :fn f :order order :layer layer} name))
  (core/handle ctx :ctx/build handle-build)
  (core/handle ctx :ctx/compact (fn [payload _next c] (compact! c payload)))
  nil)
