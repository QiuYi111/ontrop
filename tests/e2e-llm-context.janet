
(import ./harness :as t)
(import ../src/kernel/util :as u)
(import ../src/kernel/json :as json)
(import ../src/kernel/core :as core)
(import ../src/main :as app)
(import ../src/mods/core/config :as config)
(import ../src/mods/core/llm :as llm)
(import ../src/mods/core/context :as context)
(import ../src/mods/core/session :as session)
(import ../src/mods/providers/opencode :as opencode)

(defn- start-mock-http [handler]
  (def srv (net/listen "127.0.0.1" 0))
  (def [_ port] (net/localname srv))
  (def state @{:running true :srv srv :port port :requests @[]})
  (ev/go
   (fn []
     (while (state :running)
       (def r (protect (net/accept srv)))
       (if (r 0)
         (do
           (def conn (r 1))
           (ev/go (fn []
                    (var buf @"")
                    (var head nil)
                    (var hlen 0)
                    (while (not head)
                      (def cr (protect (ev/read conn 8192 nil 10)))
                      (unless (and (cr 0) (cr 1)) (break))
                      (buffer/push-string buf (cr 1))
                      (when-let [idx (string/find "\r\n\r\n" (string buf))]
                        (set head (string/slice (string buf) 0 idx))
                        (set hlen (+ idx 4))))
                    (when head
                      (def lines (u/lines head))
                      (def parts (string/split " " (first lines)))
                      (def hdrs @{})
                      (each l (slice lines 1)
                        (when-let [i (string/find ":" l)]
                          (put hdrs (string/ascii-lower (string/trim (string/slice l 0 i)))
                               (string/trim (string/slice l (inc i))))))
                      (def clen (or (scan-number (or (hdrs "content-length") "0")) 0))
                      (var body (string/slice (string buf) hlen))
                      (while (< (length body) clen)
                        (def cr (protect (ev/read conn 8192 nil 10)))
                        (unless (and (cr 0) (cr 1)) (break))
                        (set body (string body (cr 1))))
                      (def req @{:method (parts 0) :path (parts 1) :headers hdrs :body body})
                      (array/push (state :requests) req)
                      (def resp (handler req (length (state :requests))))
                      (def status (or (resp :status) 200))
                      (def ctype (or (resp :ctype) "application/json"))
                      (def rbody (or (resp :body) ""))
                      (protect
                       (ev/write conn (string "HTTP/1.1 " status " OK\r\n"
                                              "Content-Type: " ctype "\r\n"
                                              "Content-Length: " (length rbody) "\r\n"
                                              "Connection: close\r\n\r\n"
                                              rbody)))
                      (protect (net/flush conn)))
                    (protect (net/close conn)))))
         (when (state :running) (ev/sleep 0.01))))))
  state)

(defn- stop-mock-http [st]
  (put st :running false)
  (protect (net/close (st :srv))))

(t/test "DeepSeek 1M and official model capability budgets (never 48k) + opencode dispose!/re-init"
  (fn []
    (def sess-dir (string "/tmp/ontrop-llm-cfg-" (os/time)))
    (setdyn :ontrop/session-dir sess-dir)
    (def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock} :safe true}))
    (def oc-cfg {:model "deepseek-v4.1-flash" :base-url "https://opencode.ai/zen/v1"})
    (t/eq 800000 (config/effective-context-budget oc-cfg ctx))
    (core/dispose! :provider/opencode)
    (t/eq 100000 (config/effective-context-budget oc-cfg ctx))
    (core/scope :provider/opencode (opencode/init! ctx))
    (t/eq 800000 (config/effective-context-budget oc-cfg ctx))
    (def b2 (config/effective-context-budget {:model "deepseek-chat" :base-url "https://api.deepseek.com/v1"} ctx))
    (t/eq 100000 b2)
    (t/eq 8192 (config/effective-max-tokens {:model "deepseek-chat" :base-url "https://api.deepseek.com/v1"} ctx))
    (protect (os/execute ["/bin/rm" "-rf" sess-dir] :p))))

(t/test "from-env gives ONTROP_API_KEY top priority over OPENROUTER/DEEPSEEK keys"
  (fn []
    (def old-o (os/getenv "ONTROP_API_KEY"))
    (def old-d (os/getenv "DEEPSEEK_API_KEY"))
    (def old-r (os/getenv "OPENROUTER_API_KEY"))
    (os/setenv "ONTROP_API_KEY" "sk-ontrop-top")
    (os/setenv "DEEPSEEK_API_KEY" "sk-ds-other")
    (os/setenv "OPENROUTER_API_KEY" "sk-or-other")
    (def c (config/from-env))
    (t/eq "sk-ontrop-top" (c :api-key))
    (os/setenv "ONTROP_API_KEY" old-o)
    (os/setenv "DEEPSEEK_API_KEY" old-d)
    (os/setenv "OPENROUTER_API_KEY" old-r)))

(t/test "Compaction uses :effort :off, keeps recent turns without splitting tool calls, never leaves empty messages"
  (fn []
    (def tmp (string "/tmp/ontrop-cmp-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (var seen-effort nil)
    (def ctx (app/make-runtime @{:overrides @{:provider :mock :effort :high :compact-keep 2} :safe true}))
    (core/intercept ctx :llm/complete
                    (fn [payload next c]
                      (set seen-effort (payload :effort))

                      {:content "   " :usage {:in 10 :out 0}}))
    (def sess (ctx :session))
    (session/append! sess :user {:content "first task"})
    (session/append! sess :assistant {:content "" :tool-calls @[{:id "c1" :name "read" :arguments @{:path "a"}}]})
    (session/append! sess :tool {:call-id "c1" :name "read" :content "file-a"})
    (session/append! sess :assistant {:content "done a"})
    (session/append! sess :user {:content "second task"})
    (session/append! sess :assistant {:content "done b"})

    (def msgs (core/dispatch ctx :ctx/compact {:force true}))
    (t/eq :off seen-effort)
    (t/ok (> (length msgs) 1))
    (t/eq :system ((msgs 0) :role))
    (t/ok (string/find "compacted" ((msgs 0) :content)))
    (t/ok (some |(and (= :user ($ :role)) (= "second task" ($ :content))) msgs))
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "Anthropic protocol: omits temperature with thinking, merges parallel tool_results, sends cache_control & signature"
  (fn []
    (def srv
      (start-mock-http
       (fn [req n]
         {:status 200
          :ctype "text/event-stream"
          :body (string/join
                 @["event: message_start"
                   "data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":0,\"output_tokens\":0,\"cache_read_input_tokens\":0,\"cache_creation_input_tokens\":0}}}"
                   ""
                   "event: content_block_delta"
                   "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"hmm\"}}"
                   ""
                   "event: content_block_delta"
                   "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"signature_delta\",\"signature\":\"sig_xyz\"}}"
                   ""
                   "event: content_block_delta"
                   "data: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"ok\"}}"
                   ""
                   "event: message_delta"
                   "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"input_tokens\":50,\"cache_read_input_tokens\":20,\"output_tokens\":5}}"
                   ""]
                 "\n")})))
    (def ctx (app/make-runtime @{:overrides @{:provider :anthropic
                                              :model "claude-sonnet-4-5"
                                              :base-url (string "http://127.0.0.1:" (srv :port))
                                              :api-key "sk-ant-secret"
                                              :opencode-session "oc-test-123"
                                              :effort :high
                                              :temperature 0.2}
                                 :safe true}))
    (def msgs @[{:role :system :content "SYS"}
                {:role :user :content "hi"}
                {:role :assistant :content "" :thinking "t1" :thinking-signature "s1"
                 :tool-calls @[{:id "t1" :name "read" :arguments @{:path "a"}}
                               {:id "t2" :name "read" :arguments @{:path "b"}}]}
                {:role :tool :call-id "t1" :name "read" :content "A" :is-error false}
                {:role :tool :call-id "t2" :name "read" :content "B" :is-error false}])
    (def resp (llm/complete ctx (ctx :config) {:messages msgs}))
    (t/eq "ok" (resp :content))
    (t/eq "hmm" (resp :thinking))
    (t/eq "sig_xyz" (resp :thinking-signature))
    (t/eq 50 ((resp :usage) :in))
    (t/eq 20 ((resp :usage) :cache-read))
    (t/eq "oc-test-123" (get (((srv :requests) 0) :headers) "x-opencode-session"))
    (def sent (json/decode (((srv :requests) 0) :body)))
    (t/eq nil (sent "temperature"))
    (t/ok (array? (sent "system")))
    (t/eq "ephemeral" (json/get-in sent ["system" 0 "cache_control" "type"]))

    (t/eq 3 (length (sent "messages")))
    (t/eq "user" ((get (sent "messages") 2) "role"))
    (t/eq 2 (length ((get (sent "messages") 2) "content")))
    (stop-mock-http srv)))

(t/test "Anthropic replays unsigned thinking only within the current turn"
  (fn []
    (def msgs @[{:role :user :content "old"}
                {:role :assistant :content "old answer" :thinking "old think" :thinking-signature ""}
                {:role :user :content "new"}
                {:role :assistant :content "new answer" :thinking "new think" :thinking-signature ""}])
    (def [_ out] (llm/to-anthropic-messages msgs {:replay-unsigned-thinking true}))
    (t/eq 4 (length out))
    (def b1 ((out 1) :content))
    (t/eq 1 (length b1))
    (t/eq "text" ((b1 0) :type))
    (def b3 ((out 3) :content))
    (t/eq 2 (length b3))
    (t/eq "thinking" ((b3 0) :type))
    (t/eq "new think" ((b3 0) :thinking))
    (t/eq "" ((b3 0) :signature))
    (def [_ out2] (llm/to-anthropic-messages msgs))
    (t/eq 1 (length ((out2 3) :content)))))

(t/test "OpenAI/DeepSeek: retries 429, fails loudly on 502 HTML, preserves reasoning_content & malformed tool JSON error"
  (fn []
    (var mode :retry)
    (def srv
      (start-mock-http
       (fn [req n]
         (cond
           (and (= mode :retry) (= n 1))
           {:status 429 :ctype "text/plain" :body "rate limited"}

           (= mode :html502)
           {:status 502 :ctype "text/html" :body "<html><body>Bad Gateway</body></html>"}

           {:status 200
            :ctype "text/event-stream"
            :body (string/join
                   @["data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"think1\"}}]}"
                     ""
                     "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"c1\",\"function\":{\"name\":\"read\",\"arguments\":\"{bad json\"}}]}}]}"
                     ""
                     "data: {\"choices\":[{\"finish_reason\":\"tool_calls\"}],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":4}}"
                     ""
                     "data: [DONE]"
                     ""]
                   "\n")}))))
    (def ctx (app/make-runtime @{:overrides @{:provider :openai
                                              :model "deepseek-v4.1-flash"
                                              :base-url (string "http://127.0.0.1:" (srv :port))
                                              :api-key "sk-ds-secret"}
                                 :safe true}))
    (def resp (llm/complete ctx (ctx :config) {:messages @[{:role :user :content "hi"}]}))
    (t/eq 2 (length (srv :requests)))
    (t/eq "think1" (resp :reasoning-content))
    (t/ok (((resp :tool-calls) 0) :parse-error))

    (def tres (core/dispatch ctx :tool/exec {:call ((resp :tool-calls) 0)}))
    (t/eq true (tres :is-error))
    (t/ok (string/find "invalid JSON arguments" (tres :content)))

    (set mode :html502)
    (t/raises (fn [] (llm/complete ctx (ctx :config) {:messages @[{:role :user :content "hi"}]}))
              "LLM HTTP 502")
    (stop-mock-http srv)))

(t/test "bash 250KB output does not deadlock, read rejects binary, eval uses full Janet + respects :deny-tools"
  (fn []
    (def tmp (string "/tmp/ontrop-tls-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def old-cwd (os/cwd))
    (u/ensure-dir tmp)
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (spit (string tmp "/bin.dat") "abc\x00def")
    (spit (string tmp "/ok.txt") "hello")
    (def ctx (app/make-runtime @{:overrides @{:provider :mock :cwd tmp :deny-tools @["read"]} :safe true}))

    (def bres (core/dispatch ctx :tool/exec {:call {:name "bash" :arguments @{:command "python3 -c 'print(\"x\" * 260000)'"}}}))
    (t/eq false (bres :is-error))
    (t/ok (string/find "exit: 0" (bres :content)))

    (def eres1 (core/dispatch ctx :tool/exec {:call {:name "eval" :arguments @{:code "(let [x 1] (map |(+ $ x) [1 2 3]))"}}}))
    (t/eq false (eres1 :is-error))
    (t/ok (string/find "@[2 3 4]" (eres1 :content)))

    (def eres2 (core/dispatch ctx :tool/exec {:call {:name "eval" :arguments @{:code "(read \"ok.txt\")"}}}))
    (t/eq true (eres2 :is-error))
    (t/ok (string/find "denied by policy" (eres2 :content)))

    (put (ctx :config) :deny-tools @[])
    (def rres (core/dispatch ctx :tool/exec {:call {:name "read" :arguments @{:path "bin.dat"}}}))
    (t/eq true (rres :is-error))
    (t/ok (string/find "binary file" (rres :content)))

    (spit (string tmp "/grep-sample.txt") "alpha\na|b literal\nbeta\n")
    (def g-rx (core/dispatch ctx :tool/exec {:call {:name "grep" :arguments @{:pattern "alpha|beta" :path "grep-sample.txt"}}}))
    (t/eq false (g-rx :is-error))
    (t/ok (string/find "alpha" (g-rx :content)))
    (t/ok (string/find "beta" (g-rx :content)))
    (def g-lit (core/dispatch ctx :tool/exec {:call {:name "grep" :arguments @{:pattern "a|b" :mode "literal" :path "grep-sample.txt"}}}))
    (t/eq false (g-lit :is-error))
    (t/ok (string/find "a|b literal" (g-lit :content)))
    (t/eq nil (string/find "alpha" (g-lit :content)))

    (spit (string tmp "/lines.txt") "l1\nl2\nl3\n")
    (def part (core/dispatch ctx :tool/exec {:call {:name "read" :arguments @{:path "lines.txt" :limit 2}}}))
    (t/ok (string/find "(more below)" (part :content)))
    (def lastp (core/dispatch ctx :tool/exec {:call {:name "read" :arguments @{:path "lines.txt" :offset 3}}}))
    (t/ok (string/find "(EOF)" (lastp :content)))

    (spit (string tmp "/big.txt")
          (string/join (map |(string "line " $ " " (string/format "%060d" $)) (range 1200)) "\n"))
    (def big (core/dispatch ctx :tool/exec {:call {:name "read" :arguments @{:path "big.txt"}}}))
    (t/eq false (big :is-error))
    (t/ok (string/find "(more below)" (big :content)))
    (t/eq nil (string/find "tool output truncated" (big :content)))
    (t/ok (< (length (big :content)) 40000))
    (def big2 (core/dispatch ctx :tool/exec {:call {:name "read" :arguments @{:path "big.txt" :offset 1180}}}))
    (t/eq false (big2 :is-error))
    (t/ok (string/find "(EOF)" (big2 :content)))

    (os/cd old-cwd)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "system prompt asks for batched independent read-only calls"
  (fn []
    (def ctx (app/make-runtime @{:overrides @{:provider :mock} :safe true}))
    (def sys (context/system-prompt ctx))
    (t/ok (string/find "Batch independent read-only calls" sys))
    (t/ok (string/find "read, grep, glob, source" sys))))

(t/run "e2e-llm-context")
