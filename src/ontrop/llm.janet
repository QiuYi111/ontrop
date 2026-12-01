# llm.janet -- streaming model clients over curl (OpenAI-compatible and
# Anthropic), plus deterministic offline providers.
#
# Janet core has no TLS module, so HTTPS is delegated to `curl`, which exists
# on every machine this agent targets. The request body is written to a temp
# file (no pipe deadlocks for large histories) and the SSE response is read
# asynchronously through the ev loop, which keeps the UI and steering fibers
# responsive while tokens stream.

(import ./util :as u)
(import ./json :as json)
(import ./config :as config)

(defn- tmp-name [tag]
  (string "/tmp/ontrop-" tag "-" (os/time) "-"
          (math/floor (* 1000000 (math/random)))))

(defn sse-parser
  "Incremental SSE parser. Feed it raw lines; it calls on-event with
  {:event keyword-or-nil :data string} on blank-line boundaries."
  [on-event]
  (def st @{:data @[] :event nil})
  (fn [line]
    (cond
      (empty? line)
      (do
        (when (not (empty? (st :data)))
          (on-event {:event (st :event) :data (string/join (st :data) "\n")}))
        (put st :data @[])
        (put st :event nil))
      (string/has-prefix? ":" line) nil
      (string/has-prefix? "event:" line)
      (put st :event (keyword (string/trim (string/slice line 6))))
      (string/has-prefix? "data:" line)
      (array/push (st :data) (string/trim (string/slice line 5)))
      nil)))

(defn- pump-lines [pipe on-line]
  (var acc @"")
  (var more true)
  (while more
    (def chunk (ev/read pipe 65536))
    (if (nil? chunk)
      (set more false)
      (do
        (buffer/push-string acc chunk)
        (var scanning true)
        (while scanning
          (def s (string acc))
          (def nl (string/find "\n" s))
          (if (nil? nl)
            (set scanning false)
            (do
              (def line (string/slice s 0 nl))
              (def rest (string/slice s (inc nl)))
              (buffer/clear acc)
              (buffer/push-string acc rest)
              (on-line (if (string/has-suffix? "\r" line)
                         (string/slice line 0 (dec (length line)))
                         line))))))))
  (def s (string acc))
  (when (> (length s) 0) (on-line s)))

(defn- curl-args [cfg headers body-file url]
  (def args @["curl" "-sS" "-N" "--max-time" (string (or (cfg :timeout) 300))])
  (when (cfg :ipv4) (array/push args "-4"))
  (when (cfg :no-proxy) (array/push args "--noproxy" "*"))
  (array/concat args @["-X" "POST"
              "-H" "Accept: text/event-stream"
              "-H" "Content-Type: application/json"])
  (eachp [k v] headers
    (array/push args "-H" (string k ": " v)))
  (array/concat args @["--data-binary" (string "@" body-file) url]))

(defn http-stream
  "POST `body` to `url` and call on-line for every response line.
  Returns {:code :stderr}. Raises on transport failure."
  [cfg {:url url :headers headers :body body} on-line]
  (unless (u/shell-which "curl")
    (error "curl is required for network providers; use --provider mock/echo offline"))
  (def t0 (os/time))
  (def body-file (tmp-name "req"))
  (def err-file (tmp-name "err"))
  (spit body-file body)
  (def r (protect
           (os/spawn (curl-args cfg headers body-file url)
                     :p {:out :pipe :err :pipe})))
  (unless (r 0)
    (protect (os/rm body-file))
    (error (string "cannot start curl: " (r 1))))
  (def proc (r 1))
  (def raw (buffer/new 4096))
  (def code (protect (pump-lines (proc :out)
                                 (fn [line]
                                   (when (< (length raw) 65536)
                                     (buffer/push-string raw (string line "\n")))
                                   (on-line line)))))
  (def errbuf (protect (ev/read (proc :err) 8192)))
  (def rc (protect (os/proc-wait proc)))
  (protect (os/rm body-file))
  (if (not (code 0))
    (do
      (protect (os/proc-kill proc true))
      (error (string "http stream failed: " (code 1))))
    (do
      (def errtext (if (and (errbuf 0) (errbuf 1)) (string (errbuf 1)) ""))
      {:code (if (rc 0) (rc 1) -1) :stderr errtext :body (string raw)})))

(defn- check-stream-error [result]
  (def body (or (result :body) ""))
  (when (and (not (empty? body))
             (string/has-prefix? "{" (string/trim body))
             (not (string/find "data:" body)))
    (def parsed (protect (json/decode body)))
    (when (parsed 0)
      (def msg (or (json/get-in (parsed 1) ["error" "message"])
                   (json/get-in (parsed 1) ["message"])))
      (when msg (error (string "LLM error: " msg))))))

(defn- http-error [code body]
  (def parsed (protect (json/decode body)))
  (def msg
    (if (parsed 0)
      (or (json/get-in (parsed 1) ["error" "message"])
          (json/get-in (parsed 1) ["message"])
          (u/one-line body 400))
      (u/one-line body 400)))
  (error (string "LLM HTTP " code ": " msg)))

# ---------------------------------------------------------------------------
# message + tool conversion

(defn- calls-in-order [m]
  (map |(get m $) (sort (keys m))))

(defn- args-table [tc]
  (def a (tc :arguments))
  (cond
    (table? a) a
    (struct? a) (struct/to-table a)
    (and (string? a) (not (empty? a)))
    (do
      (def r (protect (json/decode a)))
      (if (r 0) (r 1) @{}))
    (if (string? a) @{} @{})))

(defn- args-string [tc]
  (def a (tc :arguments))
  (if (string? a) a (json/encode (or a @{}))))

(defn tool->openai [t]
  {:type "function"
   :function {:name (t :name)
              :description (or (t :description) "")
              :parameters (or (t :parameters) @{:type "object" :properties @{}})}})

(defn tool->anthropic [t]
  {:name (t :name)
   :description (or (t :description) "")
   :input_schema (or (t :parameters) @{:type "object" :properties @{}})})

(defn to-openai-messages [messages]
  (def out @[])
  (each m messages
    (case (m :role)
      :system (when (and (m :content) (not (empty? (m :content))))
                (array/push out {:role "system" :content (m :content)}))
      :user (array/push out {:role "user" :content (or (m :content) "")})
      :assistant
      (do
        (def msg @{:role "assistant" :content (or (m :content) "")})
        (when-let [tcs (m :tool-calls)]
          (put msg :tool_calls
               (map (fn [tc]
                      {:id (or (tc :id) (string "call_" (tc :name)))
                       :type "function"
                       :function {:name (tc :name)
                                  :arguments (args-string tc)}})
                    tcs)))
        (array/push out msg))
      :tool (array/push out {:role "tool"
                             :tool_call_id (or (m :call-id) "")
                             :content (or (m :content) "")})
      nil))
  out)

(defn- split-system [messages]
  (def system @[])
  (def rest @[])
  (each m messages
    (if (= :system (m :role))
      (when (and (m :content) (not (empty? (m :content))))
        (array/push system (m :content)))
      (array/push rest m)))
  [(string/join system "\n\n") rest])

(defn to-anthropic-messages [messages]
  (def [system rest] (split-system messages))
  (def out @[])
  (each m rest
    (case (m :role)
      :user (array/push out {:role "user" :content (or (m :content) "")})
      :assistant
      (do
        (def blocks @[])
        (when (and (m :content) (not (empty? (m :content))))
          (array/push blocks {:type "text" :text (m :content)}))
        (each tc (or (m :tool-calls) @[])
          (array/push blocks {:type "tool_use"
                              :id (or (tc :id) "")
                              :name (tc :name)
                              :input (args-table tc)}))
        (array/push out {:role "assistant" :content blocks}))
      :tool
      (array/push out {:role "user"
                       :content @[{:type "tool_result"
                                   :tool_use_id (or (m :call-id) "")
                                   :content (or (m :content) "")
                                   :is_error (m :is-error)}]})
      nil))
  [system out])

# ---------------------------------------------------------------------------
# OpenAI-compatible provider

(defn openai-complete [ctx cfg opts]
  (def model (or (opts :model) (cfg :model)))
  (def tools (opts :tools))
  (def messages (to-openai-messages (opts :messages)))
  (def body
    (merge {:model model
            :messages messages
            :stream (not= false (cfg :stream))
            :temperature (or (opts :temperature) (cfg :temperature))
            :max_tokens (or (opts :max-tokens) (config/effective-max-tokens cfg))}
           (if (and tools (not (empty? tools)))
             {:tools (map tool->openai tools) :tool_choice "auto"}
             {})
           (if (not= false (cfg :stream)) {:stream_options {:include_usage true}} {})))
  (def effort (or (opts :effort) (config/effective-effort cfg)))
  (when (and effort (not= effort :off))
    (def deepseek? (string/find "deepseek" (string/ascii-lower (or model ""))))
    (put body :reasoning_effort (string (if deepseek? (if (= effort :medium) :high effort)
                                        (if (= effort :max) :high effort)))))
  (def url (string (string/replace-all "/$" "" (cfg :base-url)) "/chat/completions"))
  (def headers {"Authorization" (string "Bearer " (cfg :api-key))})
  (def state @{:content (buffer/new 1024)
               :calls @{}      # index -> @{:id :name :args}
               :usage nil
               :stop nil
               :error nil})
  (defn handle [ev]
    (def data (ev :data))
    (when (and data (not= data "[DONE]"))
      (def parsed (protect (json/decode data)))
      (when (parsed 0)
        (def obj (parsed 1))
        (when-let [err (obj "error")]
          (put state :error (or (get err "message") (string/format "%j" err))))
        (each choice (or (obj "choices") @[])
          (when-let [delta (choice "delta")]
            (when-let [c (delta "content")]
              (when (and (string? c) (not (empty? c)))
                (buffer/push-string (state :content) c)
                (when-let [cb (opts :on-delta)] (cb c))))
            (each tc (or (delta "tool_calls") @[])
              (def idx (or (tc "index") 0))
              (def cur (or (get (state :calls) idx)
                           (do
                             (def fresh @{:id nil :name nil :args @""})
                             (put (state :calls) idx fresh)
                             fresh)))
              (when-let [id (tc "id")] (put cur :id id))
              (when-let [f (tc "function")]
                (when-let [n (f "name")] (put cur :name n))
                (when-let [a (f "arguments")]
                  (put cur :args (string (cur :args) a))))))
          (when-let [fr (choice "finish_reason")]
            (when fr (put state :stop (keyword fr)))))
        (when-let [usage (obj "usage")]
          (put state :usage {:in (or (usage "prompt_tokens") 0)
                             :out (or (usage "completion_tokens") 0)})))))
  (def parser (sse-parser handle))
  (def result (http-stream cfg {:url url :headers headers :body (json/encode body)} parser))
  (check-stream-error result)
  (when (state :error) (error (string "LLM error: " (state :error))))
  (when (not= 0 (result :code))
    (http-error (result :code) (if (empty? (result :stderr)) (result :body) (result :stderr))))
  (def calls @[])
  (each cur (calls-in-order (state :calls))
    (def args (protect (json/decode (if (empty? (cur :args)) "{}" (cur :args)))))
    (array/push calls {:id (or (cur :id) (string "call_" (length calls)))
                       :name (cur :name)
                       :arguments (if (args 0) (args 1) @{})}))
  {:content (string (state :content))
   :tool-calls (if (empty? calls) nil calls)
   :usage (or (state :usage) {:in 0 :out 0})
   :stop-reason (state :stop)
   :provider :openai
   :model model})

# ---------------------------------------------------------------------------
# Anthropic provider

(defn anthropic-complete [ctx cfg opts]
  (def model (or (opts :model) (cfg :model)))
  (def [system messages] (to-anthropic-messages (opts :messages)))
  (def tools (opts :tools))
  (def effort (or (opts :effort) (config/effective-effort cfg)))
  (def lower-model (string/ascii-lower (or model "")))
  (def lower-base (string/ascii-lower (or (cfg :base-url) "")))
  (def deepseek? (or (string/find "deepseek" lower-model)
                     (string/find "deepseek" lower-base)))
  (def budget (case effort :low 4096 :medium 8192 :high 16384 :max 32768 8192))
  (def max-tokens (or (opts :max-tokens) (config/effective-max-tokens cfg)))
  (def thinking
    (cond
      (nil? effort) {}
      (= effort :off) (if deepseek? {:thinking {:type :disabled}} {})
      deepseek? (merge {:thinking {:type :enabled}}
                       {:output_config {:effort (string (if (= effort :medium) :high effort))}})
      :else {:thinking {:type :enabled :budget_tokens budget :display :summarized}}))
  (def max-tokens*
    (if (and (not deepseek?) (not (empty? thinking)) (not= effort :off))
      (max max-tokens (+ budget 1024))
      max-tokens))
  (def body
    (merge {:model model
            :messages messages
            :max_tokens max-tokens*
            :stream (not= false (cfg :stream))
            :temperature (or (opts :temperature) (cfg :temperature))}
           (if (and system (not (empty? system))) {:system system} {})
           (if (and tools (not (empty? tools))) {:tools (map tool->anthropic tools)} {})
           thinking))
  (def base (string/replace-all "/$" "" (cfg :base-url)))
  (def url (string base "/v1/messages"))
  (def headers @{"x-api-key" (cfg :api-key)
                 "anthropic-version" "2023-06-01"})
  (def oc-session
    (or (cfg :opencode-session)
        (when (string/find "opencode" (or (cfg :base-url) ""))
          (string "ontrop-" (or (u/get-in ctx [:session :id]) (u/uid))))))
  (when oc-session (put headers "x-opencode-session" oc-session))
  (def state @{:content (buffer/new 1024)
               :thinking (buffer/new 256)
               :calls @{}      # index -> @{:id :name :json}
               :usage @{:in 0 :out 0}
               :stop nil
               :error nil})
  (defn handle [ev]
    (def data (ev :data))
    (when (and data (not (empty? data)))
      (def parsed (protect (json/decode data)))
      (when (parsed 0)
        (def obj (parsed 1))
        (def type (obj "type"))
        (case type
          "error" (put state :error (or (obj "error") (string/format "%j" obj)))
          "message_start"
          (when-let [m (obj "message")]
            (when-let [u (m "usage")]
              (put (state :usage) :in (or (u "input_tokens") 0))))
          "content_block_start"
          (do
            (def idx (or (obj "index") 0))
            (def cb (obj "content_block"))
            (when (and cb (= "tool_use" (cb "type")))
              (put (state :calls) idx {:id (cb "id") :name (cb "name")
                                       :json (buffer/new 128)})))
          "content_block_delta"
          (do
            (def idx (or (obj "index") 0))
            (def delta (obj "delta"))
            (case (delta "type")
              "text_delta"
              (when-let [t (delta "text")]
                (buffer/push-string (state :content) t)
                (when-let [cb (opts :on-delta)] (cb t)))
              "thinking_delta"
              (when-let [t (delta "thinking")]
                (buffer/push-string (state :thinking) t)
                (when-let [cb (opts :on-thinking)] (cb t)))
              "input_json_delta"
              (when-let [cur (get (state :calls) idx)]
                (when-let [p (delta "partial_json")]
                  (buffer/push-string (cur :json) p)))
              nil))
          "message_delta"
          (do
            (when-let [d (obj "delta")]
              (when-let [sr (d "stop_reason")] (put state :stop (keyword sr))))
            (when-let [u (obj "usage")]
              (put (state :usage) :out (or (u "output_tokens") 0))))
          nil)))
    )
  (def parser (sse-parser handle))
  (def result (http-stream cfg {:url url :headers headers :body (json/encode body)} parser))
  (check-stream-error result)
  (when (state :error) (error (string "LLM error: " (string/format "%j" (state :error)))))
  (when (not= 0 (result :code))
    (http-error (result :code) (if (empty? (result :stderr)) (result :body) (result :stderr))))
  (def calls @[])
  (each cur (calls-in-order (state :calls))
    (def raw (string (cur :json)))
    (def parsed (protect (json/decode (if (empty? raw) "{}" raw))))
    (array/push calls {:id (cur :id) :name (cur :name)
                       :arguments (if (parsed 0) (parsed 1) @{})}))
  {:content (string (state :content))
   :thinking (string (state :thinking))
   :tool-calls (if (empty? calls) nil calls)
   :usage (state :usage)
   :stop-reason (state :stop)
   :provider :anthropic
   :model model})

# ---------------------------------------------------------------------------
# offline providers

(defn chunk-string [s n]
  (def out @[])
  (var i 0)
  (while (< i (length s))
    (array/push out (string/slice s i (min (length s) (+ i n))))
    (+= i n))
  out)

(defn mock-complete [ctx cfg opts]
  (def script (or (u/get-in ctx [:state :mock-script])
                  (u/get-in ctx [:config :mock-script])))
  (unless script
    (error "mock provider has no script; pass --script file.janet or set :mock-script"))
  (def idx (or (u/get-in ctx [:state :mock-index]) 0))
  (def resp (get script idx))
  (unless resp
    (error (string "mock script exhausted after " idx " responses")))
  (put (ctx :state) :mock-index (inc idx))
  (def resp (if (function? resp) (resp opts) resp))
  (def content (or (resp :content) ""))
  (when-let [cb (opts :on-delta)]
    (each chunk (chunk-string content 32) (cb chunk)))
  {:content content
   :tool-calls (resp :tool-calls)
   :usage (or (resp :usage) {:in (u/token-estimate content) :out (u/token-estimate content)})
   :stop-reason (or (resp :stop-reason) :end-turn)
   :provider :mock
   :model "mock"})

(defn echo-complete [ctx cfg opts]
  (def msgs (opts :messages))
  (var last-user "")
  (each m msgs
    (when (= :user (m :role)) (set last-user (or (m :content) ""))))
  (def content
    (string "[echo provider] received " (length msgs) " messages. Last user message:\n"
            (u/one-line last-user 2000)
            "\n\nOffline mode: set an API key or configure a provider in "
            (config/config-path) " for real reasoning."))
  (when-let [cb (opts :on-delta)]
    (each chunk (chunk-string content 32) (cb chunk)))
  {:content content
   :tool-calls nil
   :usage {:in (u/token-estimate (string/join (map |(or ($ :content) "") msgs) "\n"))
           :out (u/token-estimate content)}
   :stop-reason :end-turn
   :provider :echo
   :model "echo"})

# ---------------------------------------------------------------------------

(defn complete
  "Run one model call. Returns a normalized response table.

  opts: :messages :tools :on-delta :model :temperature :max-tokens :provider"
  [ctx cfg opts]
  (def p (or (opts :provider) (config/provider-name cfg)))
  (case p
    :mock (mock-complete ctx cfg opts)
    :echo (echo-complete ctx cfg opts)
    :anthropic (do (config/require-key cfg) (anthropic-complete ctx cfg opts))
    :local (do (config/require-key cfg) (openai-complete ctx cfg opts))
    (do (config/require-key cfg) (openai-complete ctx cfg opts))))
