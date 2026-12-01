# plugins/core.janet -- the only place where the loop meets the world.
#
# Mounting this plugin wires five effects (ctx/build, llm/complete,
# session/append, tool/exec, ctx/compact, steer/poll) and the six tools.
# Unmounting it leaves a harness with no ambient authority at all -- the loop
# then fails with "unhandled effect", which is the proof that there is no
# privileged kernel.

(import ../ontrop/util :as u)
(import ../ontrop/harness :as h)
(import ../ontrop/session :as session)
(import ../ontrop/context :as context)
(import ../ontrop/llm :as llm)
(import ../ontrop/tools :as tools)
(import ../ontrop/json :as json)
(import ../ontrop/config :as config)

(defn- ui-call [ctx name & args]
  (when-let [ui (ctx :ui)]
    (when-let [f (get ui name)]
      (f ;args))))

(defn- normalize-result [r]
  (cond
    (nil? r) @{:content "" :is-error false}
    (string? r) @{:content r :is-error false}
    (buffer? r) @{:content (string r) :is-error false}
    (or (table? r) (struct? r)) @{:content (string (or (r :content) ""))
                                  :is-error (if (r :is-error) true false)}
    @{:content (string/format "%j" r) :is-error false}))

(defn- clip [ctx s]
  (u/truncate (string s) (or (u/get-in ctx [:config :tool-output-limit]) 40000) "tool output truncated"))

(defn- handle-llm [payload next ctx]
  (def cfg (ctx :config))
  (def messages (or (payload :messages) @[]))
  (def tool-specs (payload :tools))
  (ui-call ctx :status "thinking")
  (def resp
    (llm/complete ctx cfg
                  {:messages messages
                   :tools tool-specs
                   :model (payload :model)
                   :temperature (payload :temperature)
                   :max-tokens (or (payload :max-tokens)
                                   (config/effective-max-tokens cfg))
                   :effort (config/effective-effort cfg)
                   :provider (payload :provider)
                   :on-delta (fn [s] (ui-call ctx :delta s))
                   :on-thinking (fn [t] (ui-call ctx :thinking t))}))
  (ui-call ctx :status nil)
  (when (and (some |(= (resp :stop-reason) $) @[:max_tokens :length])
             (empty? (string/trim (or (resp :content) ""))))
    (ui-call ctx :error
             (string "model stopped at the output limit ("
                     (config/effective-max-tokens cfg)
                     " tokens) without text; raise :max-tokens or lower :effort")))
  resp)

(defn- handle-build [payload next ctx]
  (def sess (ctx :session))
  (def messages @[{:role :system :content (context/system-prompt ctx)}])
  (array/concat messages (session/messages sess))
  {:messages messages
   :tools (h/tool-specs ctx)
   :system (context/system-prompt ctx)})

(defn- handle-append [payload next ctx]
  (def sess (ctx :session))
  (def type (payload :type))
  (def body @{})
  (eachp [k v] payload
    (unless (= k :type) (put body k v)))
  (def ev (session/append! sess type body))
  (ui-call ctx :event ev)
  ev)

(defn- handle-tool [payload next ctx]
  (def call (payload :call))
  (def name (string (call :name)))
  (def raw-args (call :arguments))
  (def parsed-args
    (cond
      (table? raw-args) raw-args
      (struct? raw-args) (struct/to-table raw-args)
      (string? raw-args) (do
                           (def r (protect (json/decode raw-args)))
                           (if (r 0) (r 1) @{}))
      @{}))
  (def args (u/keywordize parsed-args))
  (ui-call ctx :tool-start name args)
  (def deny (or (u/get-in ctx [:config :deny-tools]) @[]))
  (def result
    (cond
      (some |(= (string $) name) deny)
      @{:content (string "tool " name " is denied by policy") :is-error true}

      (nil? (h/tool ctx name))
      @{:content (string "unknown tool " name ". Available: "
                         (string/join (h/tool-names ctx) ", "))
        :is-error true}

      (do
        (def t (h/tool ctx name))
        (def r (protect ((t :fn) args ctx)))
        (if (r 0)
          (normalize-result (r 1))
          @{:content (string "tool error: " (r 1)) :is-error true}))))
  (put result :content (clip ctx (result :content)))
  (ui-call ctx :tool-end name result)
  result)

(defn- handle-compact [payload next ctx]
  (def sess (ctx :session))
  (def messages (session/messages sess))
  (if (not (context/needs-compaction? ctx messages))
    messages
    (do
      (def budget (or (u/get-in ctx [:config :context-budget]) 48000))
      (def summary
        (try
          (do
            (def resp
              (llm/complete ctx (ctx :config)
                            {:messages
                             @[{:role :system
                                :content "You compress agent transcripts. Keep decisions, file paths, command results and open tasks. Be terse."}
                               {:role :user
                                :content (string "Summarize this transcript:\n\n"
                                                 (u/truncate (session/transcript sess) 60000 "transcript"))}]
                             :max-tokens 700
                             :no-tools true}))
            (resp :content))
          ([e] (string "[deterministic compaction]" (e)))))
      (def head (if (sess :head) (sess :head) 0))
      (session/append! sess :compaction {:summary (or summary "")
                                         :covers head
                                         :tokens (u/token-estimate (or summary ""))})
      (ui-call ctx :info (string "compacted conversation (" (u/token-estimate (or summary "")) " token summary)"))
      (session/messages sess))))

(defn- handle-steer [payload next ctx]
  (def q (u/get-in ctx [:state :steer] @[]))
  (def out (array ;q))
  (array/clear q)
  out)

(defn- sub-query
  "One-shot, tool-less LLM call exposed to sandboxed Janet as (sub-query ...).
  This is the primitive for map-reduce over long context; the budget is USD-free
  but token-bounded so a runaway loop cannot drain an account."
  [ctx q &opt opts]
  (def opts (or opts @{}))
  (def cfg (ctx :config))
  (when (= false (cfg :rlm)) (error "RLM is disabled (:rlm false)"))
  (def budget (or (cfg :rlm-budget) 100000))
  (def used (or (u/get-in ctx [:state :rlm-tokens]) 0))
  (when (>= used budget) (error (string "RLM budget exhausted (" used "/" budget ")")))
  (def r
    (llm/complete ctx cfg
                  {:messages @[{:role :system
                                :content "You are a focused sub-query. Return only the requested result."}
                               {:role :user :content (string q)}]
                   :max-tokens (min 8192 (or (opts :max-tokens) 4096))
                   :effort :low
                   :tools @[]}))
  (def usage (or (r :usage) @{}))
  (put (ctx :state) :rlm-tokens
       (+ used (or (usage :in) 0) (or (usage :out) 0)))
  (or (r :content) ""))

(defn mount [ctx]
  (each t (tools/core-tools)
    (h/add-tool ctx t))
  (def caps (tools/sandbox-caps ctx))
  (put caps "sub-query" (fn [q &opt opts] (sub-query ctx q opts)))
  (put (ctx :state) :sandbox-caps caps)
  (h/handle ctx :ctx/build handle-build)
  (h/handle ctx :llm/complete handle-llm)
  (h/handle ctx :session/append handle-append)
  (h/handle ctx :tool/exec handle-tool)
  (h/handle ctx :ctx/compact handle-compact)
  (h/handle ctx :steer/poll handle-steer)
  (h/handle ctx :harness/describe (fn [payload next ctx] (h/describe ctx)))
  nil)

(def plugin
  {:name :core
   :version 1
   :description "core effects: context, model client, session log, tools, compaction"
   :setup mount})
