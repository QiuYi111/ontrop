(import ./harness :as t)
(import ../src/ontrop/util :as u)
(import ../src/ontrop/json :as json)

# End-to-end test of the built-in web console: spawn the real CLI in --web
# mode, speak HTTP/SSE to it, and assert on the JSON API.

(def ROOT (os/cwd))
(def CAND (string ROOT "/examples/candidates/wordcount.janet"))
(def port (+ 7900 (math/floor (* 60 (math/random)))))
(def tmp (string "/tmp/ontrop-web-test-" (os/time) "-" port))
(def ws (string tmp "/ws"))
(u/ensure-dir ws)
(u/write-file (string ws "/sample.txt") "alpha\nbeta\ngamma\n")

(def cfg (string tmp "/config.janet"))
(def env (merge (os/environ)
                {"ONTROP_LINEAGE_DIR" (string tmp "/lineage")
                 "ONTROP_SESSION_DIR" (string tmp "/sessions")
                 "ONTROP_SNAPSHOT_DIR" (string tmp "/snapshots")}))

(def proc (os/spawn ["janet" "src/main.janet"
                     "--provider" "mock"
                     "--script" "examples/mock-tools.janet"
                     "--config" cfg
                     "--cwd" ws
                     "--web" "--port" (string port)]
                    :pe env))

(defn http [method path &opt body]
  (def c (net/connect "127.0.0.1" port))
  (ev/write c (string method " " path " HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
                      (if body
                        (string "Content-Length: " (length body) "\r\nContent-Type: application/json\r\n")
                        "")
                      "\r\n" (or body "")))
  (net/flush c)
  (def out @"")
  (while true
    (def chunk (protect (ev/read c 65536 nil 10)))
    (if (or (not (chunk 0)) (nil? (chunk 1))) (break)
      (buffer/push-string out (chunk 1))))
  (net/close c)
  (def s (string out))
  (def idx (string/find "\r\n\r\n" s))
  (def head (if idx (string/slice s 0 idx) s))
  (def parts (string/split " " (first (u/lines head))))
  (def status (scan-number (get parts 1)))
  {:status status
   :body (if idx (string/slice s (+ idx 4)) "")
   :raw s})

(defn get-json [path] (u/keywordize (json/decode ((http "GET" path) :body))))
(defn post-json [path body] (u/keywordize (json/decode ((http "POST" path (json/encode body)) :body))))

(defn wait-up []
  (var up false)
  (var tries 0)
  (while (and (not up) (< tries 60))
    (++ tries)
    (def r (protect (net/connect "127.0.0.1" port)))
    (if (r 0)
      (do (protect (net/close (r 1))) (set up true))
      (ev/sleep 0.15)))
  up)

(t/ok (wait-up) "server did not start")

(t/test "serves the embedded console"
  (fn []
    (def page (http "GET" "/"))
    (t/eq 200 (page :status))
    (t/ok (string/find "<title>ontrop</title>" (page :body)))
    (t/ok (string/find "EventSource" (page :body)))
    (t/ok (string/find "api/prompt" (page :body)))
    (t/ok (string/find "DeepSeek Harness" (page :body)) "design attribution present")))

(t/test "state reports config, session and messages"
  (fn []
    (def s (get-json "/api/state"))
    (t/eq false (s :busy))
    (t/ok ((s :session) :id))
    (t/eq "mock" ((s :config) :provider))
    (t/ok (= 0 (length (s :messages))))))

(t/test "prompt runs a turn and streams deltas"
  (fn []
    (def es (net/connect "127.0.0.1" port))
    (ev/write es "GET /events HTTP/1.1\r\nHost: 127.0.0.1\r\nAccept: text/event-stream\r\n\r\n")
    (net/flush es)
    (var head-text @"")
    (var head-tries 0)
    (while (and (not (string/find "hello" (string head-text))) (< head-tries 30))
      (++ head-tries)
      (def chunk (protect (ev/read es 4096 nil 3)))
      (when (and (chunk 0) (chunk 1)) (buffer/push-string head-text (chunk 1))))
    (t/ok (string/find "text/event-stream" (string head-text)) (string "headers: " (string head-text)))
    (def r (post-json "/api/prompt" {:prompt "summarize sample.txt"}))
    (t/eq true (r :ok))
    (var frames @"")
    (var done false)
    (var tries 0)
    (while (and (not done) (< tries 80))
      (++ tries)
      (def chunk (protect (ev/read es 8192 nil 2)))
      (when (and (chunk 0) (chunk 1))
        (buffer/push-string frames (chunk 1))
        (when (string/find "turn-end" (string frames)) (set done true))))
    (t/ok done (string "no turn-end event; got " (u/one-line (string frames) 600)))
    (t/ok (string/find "text-delta" (string frames)) (u/one-line (string frames) 400))
    (protect (net/close es))
    (def sess (get-json "/api/session"))
    (t/ok (>= (length (sess :messages)) 4))
    (t/ok (string/find "sample.txt has 3 lines" (json/encode (sess :messages))))))

(t/test "fork and tree events are exposed"
  (fn []
    (def sess (get-json "/api/session"))
    (def first-user (some |(when (= "user" ($ :type)) ($ :id)) (sess :events)))
    (t/ok first-user)
    (def r (post-json "/api/fork" {:id first-user :label "test-branch"}))
    (t/eq true (r :ok))
    (def sess2 (get-json "/api/session"))
    (t/ok (some |(= "fork" ($ :type)) (sess2 :events)))))

(t/test "snapshot arms, captures a tool effect, restores with injection"
  (fn []
    (t/eq true ((post-json "/api/snapshot" {}) :ok))
    (post-json "/api/prompt" {:prompt "run the tools again"})
    (var snaps @[])
    (var tries 0)
    (while (and (empty? snaps) (< tries 80))
      (++ tries)
      (ev/sleep 0.15)
      (set snaps ((get-json "/api/snapshots") :snapshots)))
    (t/ok (not (empty? snaps)) "no snapshot captured")
    (def path ((last snaps) :path))
    (def r (post-json "/api/restore" {:path path
                                      :value {:content "INJECTED-VIA-WEB"
                                              :isError false}}))
    (t/eq true (r :ok))
    (def sess (get-json "/api/session"))
    (t/ok (string/find "INJECTED-VIA-WEB" (json/encode (sess :events))))))

(t/test "config round-trips through the API and the file"
  (fn []
    (def r (post-json "/api/config" {:provider "openai"
                                     :model "test-model"
                                     :baseUrl "http://127.0.0.1:9/v1"
                                     :apiKey "sk-test-key"
                                     :contextBudget 1234}))
    (t/eq true (r :ok))
    (def c (get-json "/api/config"))
    (t/eq "openai" (c :provider))
    (t/eq "test-model" (c :model))
    (t/eq true (c :hasKey))
    (t/ok (u/read-file cfg))
    (t/ok (string/find "sk-test-key" (u/read-file cfg)))))

(t/test "evolution endpoints admit and roll back"
  (fn []
    (def r (post-json "/api/evolve" {:path CAND}))
    (t/eq true (r :ok))
    (def entries ((get-json "/api/lineage") :entries))
    (t/eq 1 (length entries) (json/encode entries))
    (t/eq "wordcount" ((entries 0) :name))
    (t/eq "admitted" ((entries 0) :verdict))
    (def rb (post-json "/api/rollback" {:hash ((entries 0) :hash)}))
    (t/eq true (rb :ok))))

(t/test "shutdown stops the server"
  (fn []
    (def r (post-json "/api/shutdown" {}))
    (t/eq true (r :ok))
    (var exited false)
    (var tries 0)
    (while (and (not exited) (< tries 40))
      (++ tries)
      (ev/sleep 0.1)
      (def c (protect (net/connect "127.0.0.1" port)))
      (if (c 0) (protect (net/close (c 1))) (set exited true)))
    (t/ok exited "server still accepting connections")))

(t/run "web")
