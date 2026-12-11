
(import ../../kernel/util :as u)
(import ../../kernel/json :as json)
(import ../../kernel/core :as core)
(import ./config :as config)

(setdyn :ontrop/ns "llm")

(def status-sentinel "__ONTROP_HTTP_STATUS__:")

(defn- tmp-name [tag]
  (string "/tmp/ontrop-" tag "-" (os/time) "-"
          (math/floor (* 1000000 (math/random)))))

(defn- cfg-svc [ctx]
  {:effective-max-tokens (fn [cfg] (config/effective-max-tokens cfg ctx))
   :effective-context-budget (fn [cfg] (config/effective-context-budget cfg ctx))
   :effective-effort config/effective-effort
   :provider-name config/provider-name
   :config-path config/config-path
   :require-key config/require-key
   :model-info (fn [cfg] (config/model-info ctx cfg))})

(defn sse-parser [on-event]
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
  (var http-status nil)
  (defn handle-line [raw-line]
    (def line (if (string/has-suffix? "\r" raw-line)
                (string/slice raw-line 0 (dec (length raw-line)))
                raw-line))
    (if (string/has-prefix? status-sentinel line)
      (set http-status (scan-number (string/trim (string/slice line (length status-sentinel)))))
      (on-line line)))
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
              (handle-line line)))))))
  (def s (string acc))
  (when (> (length s) 0) (handle-line s))
  http-status)

(defn- write-curl-config [hdr-file headers]
  (def buf (buffer/new 256))
  (buffer/push-string buf "header = \"Accept: text/event-stream\"\n")
  (buffer/push-string buf "header = \"Content-Type: application/json\"\n")
  (eachp [k v] headers
    (def clean-v (string/replace-all "\"" "\\\"" (string v)))
    (buffer/push-string buf (string "header = \"" k ": " clean-v "\"\n")))
  (spit hdr-file (string buf))
  (protect (os/execute ["/bin/chmod" "600" hdr-file] :p)))

(defn- curl-args [cfg hdr-file body-file url]
  (def args @["curl" "-sS" "-N" "--max-time" (string (or (cfg :timeout) 300))])
  (when (cfg :ipv4) (array/push args "-4"))
  (when (cfg :no-proxy) (array/push args "--noproxy" "*"))
  (array/concat args @["-X" "POST"
                       "-K" hdr-file
                       "--data-binary" (string "@" body-file)
                       "-w" (string "\n" status-sentinel "%{http_code}\n")
                       url]))

(defn http-stream-once [ctx cfg {:url url :headers headers :body body} on-line]
  (unless (u/shell-which "curl")
    (error "curl is required for network providers; use --provider mock/echo offline"))
  (def body-file (tmp-name "req"))
  (def hdr-file (tmp-name "hdr"))
  (spit body-file body)
  (protect (os/execute ["/bin/chmod" "600" body-file] :p))
  (write-curl-config hdr-file headers)
  (def r (protect
           (os/spawn (curl-args cfg hdr-file body-file url)
                     :p {:out :pipe :err :pipe})))
  (unless (r 0)
    (protect (os/rm body-file))
    (protect (os/rm hdr-file))
    (error (string "cannot start curl: " (r 1))))
  (def proc (r 1))
  (def procs (when ctx (u/get-in ctx [:state :active-procs])))
  (when procs (put procs proc true))
  (def raw (buffer/new 4096))
  (def code (protect (pump-lines (proc :out)
                                 (fn [line]
                                   (when (< (length raw) 65536)
                                     (buffer/push-string raw (string line "\n")))
                                   (on-line line)))))
  (def errbuf (protect (ev/read (proc :err) 8192)))
  (def rc (protect (os/proc-wait proc)))
  (when procs (put procs proc nil))
  (protect (os/rm body-file))
  (protect (os/rm hdr-file))
  (if (not (code 0))
    (do
      (protect (os/proc-kill proc true))
      (error (string "http stream failed: " (code 1))))
    (do
      (def errtext (if (and (errbuf 0) (errbuf 1)) (string (errbuf 1)) ""))
      {:code (if (rc 0) (rc 1) -1)
       :http-status (code 1)
       :stderr errtext
       :body (string raw)})))

(defn- retryable-status? [st]
  (and (number? st) (some |(= st $) @[429 500 502 503 529])))

(defn- retryable-curl? [rc]
  (and (number? rc) (some |(= rc $) @[7 28 52 56])))

(defn- http-error [code body]
  (def parsed (protect (json/decode body)))
  (def msg
    (if (parsed 0)
      (or (json/get-in (parsed 1) ["error" "message"])
          (json/get-in (parsed 1) ["message"])
          (u/one-line body 400))
      (u/one-line body 400)))
  (error (string "LLM HTTP " code ": " msg)))

(defn http-stream [ctx cfg req on-line]
  (var attempt 0)
  (var last-res nil)
  (while (< attempt 4)
    (when (and ctx (u/get-in ctx [:state :cancelled]))
      (error "cancelled"))
    (def res (http-stream-once ctx cfg req on-line))
    (when (and ctx (u/get-in ctx [:state :cancelled]))
      (error "cancelled"))
    (set last-res res)
    (def hs (res :http-status))
    (def rc (res :code))
    (def need-retry? (and (< attempt 3)
                          (or (retryable-status? hs) (retryable-curl? rc))))
    (if need-retry?
      (do
        (def wait-s (math/pow 2 attempt))
        (++ attempt)
        (ev/sleep wait-s))
      (break)))
  (def hs (last-res :http-status))
  (def rc (last-res :code))
  (when (and (number? hs) (>= hs 400))
    (http-error hs (if (empty? (last-res :body)) (last-res :stderr) (last-res :body))))
  (when (not= 0 rc)
    (http-error rc (if (empty? (last-res :stderr)) (last-res :body) (last-res :stderr))))
  last-res)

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

(defn- calls-in-order [m]
  (map |(get m $) (sort (keys m))))

(defn- args-table [tc]
  (def a (tc :arguments))
  (cond
    (table? a) a
    (struct? a) (struct/to-table a)
    (and (string? a) (not (empty? a)))
    (let [r (protect (json/decode a))] (if (r 0) (r 1) @{}))
    @{}))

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
        (when (and (m :reasoning-content) (not (empty? (m :reasoning-content))))
          (put msg :reasoning_content (m :reasoning-content)))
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

(defn- push-anthropic-user! [out block]
  (def last-m (last out))
  (if (and last-m (= "user" (last-m :role)))
    (do
      (def c (last-m :content))
      (if (string? c)
        (put last-m :content @[{:type "text" :text c} block])
        (array/push c block)))
    (array/push out @{:role "user" :content @[block]})))

(defn- last-user-index [msgs]
  (var idx nil)
  (eachp [i m] msgs
    (when (= :user (m :role)) (set idx i)))
  idx)

(defn to-anthropic-messages [messages &opt opts]
  (def opts (or opts @{}))
  (def replay-unsigned? (opts :replay-unsigned-thinking))
  (def [system rest] (split-system messages))
  (def last-user (last-user-index rest))
  (def out @[])
  (eachp [i m] rest
    (case (m :role)
      :user
      (push-anthropic-user! out {:type "text" :text (or (m :content) "")})
      :assistant
      (do
        (def blocks @[])
        (def current-turn? (or (nil? last-user) (> i last-user)))
        (when (and (m :thinking) (not (empty? (m :thinking)))
                   current-turn?
                   (or (and (m :thinking-signature)
                            (not (empty? (m :thinking-signature))))
                       replay-unsigned?))
          (array/push blocks {:type "thinking"
                              :thinking (m :thinking)
                              :signature (or (m :thinking-signature) "")}))
        (when (and (m :content) (not (empty? (m :content))))
          (array/push blocks {:type "text" :text (m :content)}))
        (each tc (or (m :tool-calls) @[])
          (array/push blocks {:type "tool_use"
                              :id (or (tc :id) "")
                              :name (tc :name)
                              :input (args-table tc)}))
        (when (not (empty? blocks))
          (array/push out @{:role "assistant" :content blocks})))
      :tool
      (push-anthropic-user! out {:type "tool_result"
                                 :tool_use_id (or (m :call-id) "")
                                 :content (or (m :content) "")
                                 :is_error (if (m :is-error) true false)})
      nil))
  [system out])

(defn- apply-request-hook [ctx req]
  (if (and ctx (core/handled? ctx :llm/request))
    (core/dispatch ctx :llm/request req)
    req))

(defn openai-complete [ctx cfg opts]
  (def cs (cfg-svc ctx))
  (def model (or (opts :model) (cfg :model)))
  (def tools (opts :tools))
  (def messages (to-openai-messages (opts :messages)))
  (def stream? (if (nil? (opts :stream)) (not= false (cfg :stream)) (opts :stream)))
  (def body
    (merge @{:model model
             :messages messages
             :stream stream?
             :temperature (or (opts :temperature) (cfg :temperature))
             :max_tokens (or (opts :max-tokens) ((cs :effective-max-tokens) cfg))}
           (if (and tools (not (empty? tools)))
             {:tools (map tool->openai tools) :tool_choice "auto"}
             {})
           (if stream? {:stream_options {:include_usage true}} {})
           (or (cfg :extra-body) @{})
           (or (opts :extra-body) @{})))
  (def effort (or (opts :effort) ((cs :effective-effort) cfg)))
  (when (and effort (not= effort :off))
    (put body :reasoning_effort (string (if (= effort :max) :high effort))))
  (def url (string (string/replace-all "/$" "" (cfg :base-url)) "/chat/completions"))
  (def headers (merge @{"Authorization" (string "Bearer " (cfg :api-key))}
                      (or (cfg :headers) @{})
                      (or (opts :headers) @{})))
  (def req (apply-request-hook ctx @{:url url :headers headers :body body
                                     :provider :openai :model model :effort effort :cfg cfg}))
  (def state @{:content (buffer/new 1024) :reasoning (buffer/new 256)
               :calls @{} :usage nil :stop nil :error nil})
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
            (when-let [rc (delta "reasoning_content")]
              (when (and (string? rc) (not (empty? rc)))
                (buffer/push-string (state :reasoning) rc)
                (when-let [cb (opts :on-thinking)] (cb rc))))
            (when-let [c (delta "content")]
              (when (and (string? c) (not (empty? c)))
                (buffer/push-string (state :content) c)
                (when-let [cb (opts :on-delta)] (cb c))))
            (each tc (or (delta "tool_calls") @[])
              (def idx (or (tc "index") 0))
              (def cur (or (get (state :calls) idx)
                           (do (def fresh @{:id nil :name nil :args @""})
                               (put (state :calls) idx fresh) fresh)))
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
  (def result (http-stream ctx cfg {:url (req :url) :headers (req :headers)
                                    :body (json/encode (req :body))}
                           (if stream? parser (fn [_] nil))))
  (when (not stream?)
    (def parsed (protect (json/decode (result :body))))
    (when (parsed 0)
      (def obj (parsed 1))
      (when-let [err (obj "error")]
        (put state :error (or (get err "message") (string/format "%j" err))))
      (when-let [c0 (first (or (obj "choices") @[]))]
        (when-let [m (c0 "message")]
          (when-let [c (m "content")] (buffer/push-string (state :content) c))
          (when-let [rc (m "reasoning_content")] (buffer/push-string (state :reasoning) rc))
          (var idx 0)
          (each tc (or (m "tool_calls") @[])
            (def f (or (tc "function") @{}))
            (put (state :calls) idx @{:id (tc "id") :name (f "name") :args (or (f "arguments") "{}")})
            (++ idx)))
        (when-let [fr (c0 "finish_reason")] (put state :stop (keyword fr))))
      (when-let [u (obj "usage")]
        (put state :usage {:in (or (u "prompt_tokens") 0)
                           :out (or (u "completion_tokens") 0)}))))
  (check-stream-error result)
  (when (state :error) (error (string "LLM error: " (state :error))))
  (def calls @[])
  (each cur (calls-in-order (state :calls))
    (def raw (if (empty? (cur :args)) "{}" (string (cur :args))))
    (def args (protect (json/decode raw)))
    (if (args 0)
      (array/push calls {:id (or (cur :id) (string "call_" (length calls)))
                         :name (cur :name)
                         :arguments (args 1)})
      (array/push calls {:id (or (cur :id) (string "call_" (length calls)))
                         :name (cur :name)
                         :arguments @{}
                         :parse-error (string (args 1))
                         :raw-args raw})))
  {:content (string (state :content))
   :reasoning-content (string (state :reasoning))
   :tool-calls (if (empty? calls) nil calls)
   :usage (or (state :usage) {:in 0 :out 0})
   :stop-reason (state :stop)
   :provider :openai
   :model model})

(defn anthropic-complete [ctx cfg opts]
  (def cs (cfg-svc ctx))
  (def model (or (opts :model) (cfg :model)))
  (def info ((cs :model-info) cfg))
  (def replay-unsigned?
    (or (cfg :replay-unsigned-thinking)
        (info :replay-unsigned-thinking)))
  (def [system messages] (to-anthropic-messages (opts :messages)
                                                {:replay-unsigned-thinking replay-unsigned?}))
  (def tools (opts :tools))
  (def stream? (if (nil? (opts :stream)) (not= false (cfg :stream)) (opts :stream)))
  (def effort (or (opts :effort) ((cs :effective-effort) cfg)))
  (def budget (case effort :low 4096 :medium 8192 :high 16384 :max 32768 8192))
  (def max-tokens (or (opts :max-tokens) ((cs :effective-max-tokens) cfg)))
  (def thinking-on? (and (not (nil? effort)) (not= effort :off)))
  (def thinking
    (if thinking-on?
      {:thinking {:type :enabled :budget_tokens budget :display :summarized}}
      {}))
  (def max-tokens*
    (if thinking-on?
      (max max-tokens (+ budget 1024))
      max-tokens))
  (def sys-field
    (when (and system (not (empty? system)))
      (if (info :prompt-cache)
        {:system @[{:type "text" :text system :cache_control {:type "ephemeral"}}]}
        {:system system})))
  (def body
    (merge @{:model model
             :messages messages
             :max_tokens max-tokens*
             :stream stream?}
           (if thinking-on? {} {:temperature (or (opts :temperature) (cfg :temperature))})
           (or sys-field {})
           (if (and tools (not (empty? tools))) {:tools (map tool->anthropic tools)} {})
           thinking
           (or (cfg :extra-body) @{})
           (or (opts :extra-body) @{})))
  (def base (string/replace-all "/$" "" (cfg :base-url)))
  (def url (string base "/v1/messages"))
  (def headers (merge @{"x-api-key" (cfg :api-key) "anthropic-version" "2023-06-01"}
                      (or (cfg :headers) @{})
                      (or (opts :headers) @{})))
  (def req (apply-request-hook ctx @{:url url :headers headers :body body
                                     :provider :anthropic :model model :effort effort :cfg cfg}))
  (def state @{:content (buffer/new 1024) :thinking (buffer/new 256)
               :signature (buffer/new 128) :calls @{}
               :usage @{:in 0 :out 0 :cache-read 0 :cache-create 0}
               :stop nil :error nil})
  (defn handle [ev]
    (def data (ev :data))
    (when (and data (not (empty? data)))
      (def parsed (protect (json/decode data)))
      (when (parsed 0)
        (def obj (parsed 1))
        (case (obj "type")
          "error" (put state :error (or (obj "error") (string/format "%j" obj)))
          "message_start"
          (when-let [u (json/get-in obj ["message" "usage"])]
            (put (state :usage) :in (or (u "input_tokens") 0))
            (put (state :usage) :cache-read (or (u "cache_read_input_tokens") 0))
            (put (state :usage) :cache-create (or (u "cache_creation_input_tokens") 0)))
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
              "signature_delta"
              (when-let [sig (delta "signature")]
                (buffer/push-string (state :signature) sig))
              "input_json_delta"
              (when-let [cur (get (state :calls) idx)]
                (when-let [p (delta "partial_json")]
                  (buffer/push-string (cur :json) p)))
              nil))
          "message_delta"
          (do
            (when-let [sr (json/get-in obj ["delta" "stop_reason"])]
              (put state :stop (keyword sr)))
            (when-let [u (obj "usage")]
              (when-let [v (u "input_tokens")] (put (state :usage) :in v))
              (when-let [v (u "output_tokens")] (put (state :usage) :out v))
              (when-let [v (u "cache_read_input_tokens")] (put (state :usage) :cache-read v))
              (when-let [v (u "cache_creation_input_tokens")] (put (state :usage) :cache-create v))))
          nil))))
  (def parser (sse-parser handle))
  (def result (http-stream ctx cfg {:url (req :url) :headers (req :headers)
                                    :body (json/encode (req :body))}
                           (if stream? parser (fn [_] nil))))
  (when (not stream?)
    (def parsed (protect (json/decode (result :body))))
    (when (parsed 0)
      (def obj (parsed 1))
      (when-let [err (obj "error")] (put state :error err))
      (var idx 0)
      (each blk (or (obj "content") @[])
        (case (blk "type")
          "text" (buffer/push-string (state :content) (or (blk "text") ""))
          "thinking" (do
                       (buffer/push-string (state :thinking) (or (blk "thinking") ""))
                       (buffer/push-string (state :signature) (or (blk "signature") "")))
          "tool_use" (do
                       (put (state :calls) idx @{:id (blk "id") :name (blk "name")
                                                 :json (buffer/push-string (buffer/new 64) (json/encode (or (blk "input") @{})))})
                       (++ idx))
          nil))
      (when-let [u (obj "usage")]
        (put (state :usage) :in (or (u "input_tokens") 0))
        (put (state :usage) :out (or (u "output_tokens") 0))
        (put (state :usage) :cache-read (or (u "cache_read_input_tokens") 0))
        (put (state :usage) :cache-create (or (u "cache_creation_input_tokens") 0)))))
  (check-stream-error result)
  (when (state :error) (error (string "LLM error: " (string/format "%j" (state :error)))))
  (def calls @[])
  (each cur (calls-in-order (state :calls))
    (def raw (string (cur :json)))
    (def raw* (if (empty? raw) "{}" raw))
    (def parsed (protect (json/decode raw*)))
    (if (parsed 0)
      (array/push calls {:id (cur :id) :name (cur :name) :arguments (parsed 1)})
      (array/push calls {:id (cur :id) :name (cur :name) :arguments @{}
                         :parse-error (string (parsed 1)) :raw-args raw*})))
  {:content (string (state :content))
   :thinking (string (state :thinking))
   :thinking-signature (string (state :signature))
   :tool-calls (if (empty? calls) nil calls)
   :usage (state :usage)
   :stop-reason (state :stop)
   :provider :anthropic
   :model model})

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
   :thinking (or (resp :thinking) "")
   :thinking-signature (or (resp :thinking-signature) "")
   :reasoning-content (or (resp :reasoning-content) "")
   :tool-calls (resp :tool-calls)
   :usage (or (resp :usage) {:in (u/token-estimate content) :out (u/token-estimate content)})
   :stop-reason (or (resp :stop-reason) :end-turn)
   :provider :mock
   :model "mock"})

(defn echo-complete [ctx cfg opts]
  (def cs (cfg-svc ctx))
  (def msgs (opts :messages))
  (var last-user "")
  (each m msgs
    (when (= :user (m :role)) (set last-user (or (m :content) ""))))
  (def content
    (string "[echo provider] received " (length msgs) " messages. Last user message:\n"
            (u/one-line last-user 2000)
            "\n\nOffline mode: set an API key or configure a provider in "
            ((cs :config-path)) " for real reasoning."))
  (when-let [cb (opts :on-delta)]
    (each chunk (chunk-string content 32) (cb chunk)))
  {:content content
   :tool-calls nil
   :usage {:in (u/token-estimate (string/join (map |(or ($ :content) "") msgs) "\n"))
           :out (u/token-estimate content)}
   :stop-reason :end-turn
   :provider :echo
   :model "echo"})

(defn complete [ctx cfg opts]
  (def cs (cfg-svc ctx))
  (def p (or (opts :provider) ((cs :provider-name) cfg)))
  (case p
    :mock (mock-complete ctx cfg opts)
    :echo (echo-complete ctx cfg opts)
    :anthropic (do ((cs :require-key) cfg) (anthropic-complete ctx cfg opts))
    (do ((cs :require-key) cfg) (openai-complete ctx cfg opts))))

(defn- emit-ui [ctx tag payload]
  (when (and ctx (core/handled? ctx tag))
    (core/dispatch ctx tag payload)))

(defn- handle-llm [payload next ctx]
  (def cfg (ctx :config))
  (def cs (cfg-svc ctx))
  (emit-ui ctx :ui/status {:status "thinking"})
  (def resp
    (complete ctx cfg
              {:messages (or (payload :messages) @[])
               :tools (payload :tools)
               :model (payload :model)
               :temperature (payload :temperature)
               :max-tokens (or (payload :max-tokens)
                               ((cs :effective-max-tokens) cfg))
               :effort (or (payload :effort) ((cs :effective-effort) cfg))
               :provider (payload :provider)
               :stream (payload :stream)
               :headers (payload :headers)
               :extra-body (payload :extra-body)
               :on-delta (fn [s] (emit-ui ctx :ui/delta {:text s}))
               :on-thinking (fn [t] (emit-ui ctx :ui/thinking {:text t}))}))
  (when-let [u (resp :usage)]
    (def total-in (+ (or (u :in) 0) (or (u :cache-read) 0) (or (u :cache-create) 0)))
    (when (> total-in 0)
      (put (ctx :state) :last-usage-in total-in)
      (put (ctx :state) :last-usage-event-id (u/get-in ctx [:session :head]))))
  (emit-ui ctx :ui/status {:status nil})
  resp)

(defn- handle-abort [payload next ctx]
  (when-let [procs (u/get-in ctx [:state :active-procs])]
    (eachp [proc _] procs
      (protect (os/proc-kill proc true))))
  true)

(defn init! [ctx]
  (core/handle ctx :llm/request (fn [req _ _] req))
  (core/handle ctx :llm/complete handle-llm)
  (core/handle ctx :llm/abort handle-abort)
  nil)
