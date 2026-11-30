(import ./harness :as t)
(import ../src/ontrop/llm :as llm)
(import ../src/ontrop/json :as json)
(import ../src/ontrop/harness :as h)
(import ../src/ontrop/config :as config)

(defn- ctx [script]
  (def cx (h/make-harness))
  (put cx :config (merge (config/defaults) {:provider :mock}))
  (put cx :state @{:mock-script script :mock-index 0})
  cx)

(t/test "mock provider consumes a script in order"
  (fn []
    (def cx (ctx @[{:content "one"} {:content "two"}]))
    (def a (llm/complete cx (cx :config) {:messages @[]}))
    (def b (llm/complete cx (cx :config) {:messages @[]}))
    (t/eq "one" (a :content))
    (t/eq "two" (b :content))
    (t/eq :mock (a :provider))))

(t/test "mock script exhaustion raises"
  (fn []
    (def cx (ctx @[{:content "only"}]))
    (llm/complete cx (cx :config) {:messages @[]})
    (t/raises (fn [] (llm/complete cx (cx :config) {:messages @[]})) "exhausted")))

(t/test "mock supports function responses inspecting the prompt"
  (fn []
    (def cx (ctx @[(fn [opts]
                     (def sys ((opts :messages) 0))
                     {:content (if (string/find "SYSTEM" (sys :content)) "seen" "missing")})]))
    (def r (llm/complete cx (cx :config)
                         {:messages @[{:role :system :content "SYSTEM PROMPT"}]}))
    (t/eq "seen" (r :content))))

(t/test "mock streams content through on-delta"
  (fn []
    (def cx (ctx @[{:content (string/repeat "abcde" 40)}]))
    (def got @"")
    (def r (llm/complete cx (cx :config) {:messages @[] :on-delta (fn [s] (buffer/push-string got s))}))
    (t/eq (r :content) (string got))
    (t/ok (> (length (string got)) 100))))

(t/test "mock tool calls pass through"
  (fn []
    (def cx (ctx @[{:content "" :tool-calls @[{:id "c1" :name "read" :arguments @{:path "a"}}]}]))
    (def r (llm/complete cx (cx :config) {:messages @[]}))
    (t/eq "read" (((r :tool-calls) 0) :name))
    (t/eq "a" (get-in ((r :tool-calls) 0) [:arguments :path]))))

(t/test "echo provider is deterministic offline"
  (fn []
    (def cx (ctx @[]))
    (def r (llm/complete cx (cx :config) {:provider :echo
                                          :messages @[{:role :user :content "hello"}]}))
    (t/ok (string/find "echo provider" (r :content)))
    (t/ok (string/find "hello" (r :content)))
    (t/eq :echo (r :provider))))

(t/test "openai message conversion"
  (fn []
    (def msgs @[{:role :system :content "sys"}
                {:role :user :content "u"}
                {:role :assistant :content "a" :tool-calls @[{:id "c1" :name "read" :arguments @{:path "x"}}]}
                {:role :tool :call-id "c1" :name "read" :content "data" :is-error false}])
    (def out (llm/to-openai-messages msgs))
    (t/eq 4 (length out))
    (t/eq "sys" ((out 0) :content))
    (t/eq "read" (json/get-in (out 2) [:tool_calls 0 :function :name]))
    (t/eq "{\"path\":\"x\"}" (json/get-in (out 2) [:tool_calls 0 :function :arguments]))
    (t/eq "c1" ((out 3) :tool_call_id))))

(t/test "anthropic message conversion splits system"
  (fn []
    (def msgs @[{:role :system :content "sys"}
                {:role :user :content "u"}
                {:role :assistant :content "" :tool-calls @[{:id "c1" :name "read" :arguments @{:path "x"}}]}
                {:role :tool :call-id "c1" :name "read" :content "data" :is-error true}])
    (def [system out] (llm/to-anthropic-messages msgs))
    (t/eq "sys" system)
    (t/eq 3 (length out))
    (t/eq "user" ((out 0) :role))
    (t/eq "tool_use" (json/get-in (out 1) [:content 0 :type]))
    (t/eq "tool_result" (json/get-in (out 2) [:content 0 :type]))
    (t/eq true (json/get-in (out 2) [:content 0 :is_error]))))

(t/test "tool schema conversion"
  (fn []
    (def spec {:name "t" :description "d"
               :parameters {:type "object" :properties @{} :required @[]}})
    (def o (llm/tool->openai spec))
    (t/eq "function" (o :type))
    (t/eq "t" (json/get-in o [:function :name]))
    (def a (llm/tool->anthropic spec))
    (t/eq "t" (a :name))
    (t/ok (a :input_schema))))

(t/test "sse parser groups data lines into events"
  (fn []
    (def events @[])
    (def feed (llm/sse-parser (fn [e] (array/push events e))))
    (each line ["event: message_start" "data: {\"a\":1}" "" ": comment" "data: [DONE]" ""]
      (feed line))
    (t/eq 2 (length events))
    (t/eq :message_start ((events 0) :event))
    (t/eq "{\"a\":1}" ((events 0) :data))
    (t/eq "[DONE]" ((events 1) :data))))

(t/test "chunk-string splits without losing bytes"
  (fn []
    (t/eq @["abc" "def"] (llm/chunk-string "abcdef" 3))
    (t/eq (string/repeat "x" 101) (string/join (llm/chunk-string (string/repeat "x" 101) 7) ""))))

(t/test "require-key rejects network providers without a key"
  (fn []
    (t/raises (fn [] (config/require-key {:provider :openai :api-key nil})) "no API key")
    (t/eq {:provider :mock}
          (config/require-key {:provider :mock :api-key nil}))))

(t/run "llm")
