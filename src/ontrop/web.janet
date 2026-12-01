# web.janet -- the built-in single-file web console.
#
#   ontrop --web            # http://127.0.0.1:7788
#   ontrop --web --port 0   # pick a free port
#
# Zero dependencies: Janet's `net` + `ev` serve the HTML embedded at build time
# (tools/embed.janet), stream agent events over SSE, and accept commands over
# JSON POSTs. The page can prompt, steer, cancel, fork, snapshot/restore and
# drive the evolution engine -- it is a thin skin over the same SDK the CLI uses.

(import ./json :as json)
(import ./util :as u)
(import ./paths :as paths)
(import ./agent :as agent)
(import ./session :as session)
(import ./evolve :as evolve)
(import ./snapshot :as snap)
(import ./ui :as ui)
(import ./config :as config)
(import ./web_assets :as assets)

(defn- status-text [code]
  (case code 200 "OK" 204 "No Content" 400 "Bad Request" 404 "Not Found"
    405 "Method Not Allowed" 500 "Internal Server Error" "OK"))

(defn broadcast [srv ev]
  (each ch (srv :clients)
    (protect (ev/give ch ev))))

(defn- respond [conn code ctype body]
  (def b (if (string? body) body (json/encode body)))
  (protect
   (ev/write conn (string "HTTP/1.1 " code " " (status-text code) "\r\n"
                          "Content-Type: " ctype "\r\n"
                          "Content-Length: " (length b) "\r\n"
                          "Cache-Control: no-store\r\n"
                          "Access-Control-Allow-Origin: *\r\n"
                          "Connection: close\r\n\r\n"
                          b)))
  (protect (net/flush conn))
  (protect (net/close conn)))

(defn- respond-json [conn code obj]
  (respond conn code "application/json; charset=utf-8" obj))

(defn- respond-error [conn code msg]
  (respond-json conn code {:error (string msg)}))

(defn- read-http [conn]
  (var buf "")
  (var head nil)
  (var hlen 0)
  (while (not head)
    (def r (protect (ev/read conn 8192 nil 30)))
    (unless (and (r 0) (r 1)) (error "incomplete request"))
    (set buf (string buf (r 1)))
    (def idx (string/find "\r\n\r\n" buf))
    (when idx
      (set head (string/slice buf 0 idx))
      (set hlen (+ idx 4))))
  (def lines (u/lines head))
  (def first-line (first lines))
  (def parts (string/split " " first-line))
  (def method (string/ascii-lower (or (parts 0) "get")))
  (def raw-path (or (parts 1) "/"))
  (def qidx (string/find "?" raw-path))
  (def path (if qidx (string/slice raw-path 0 qidx) raw-path))
  (def headers @{})
  (each line (slice lines 1)
    (def i (string/find ":" line))
    (when i
      (put headers (string/ascii-lower (string/trim (string/slice line 0 i)))
           (string/trim (string/slice line (inc i))))))
  (def clen (or (scan-number (or (headers "content-length") "0")) 0))
  (var body (string/slice buf hlen))
  (while (< (length body) clen)
    (def r (protect (ev/read conn 8192 nil 30)))
    (unless (and (r 0) (r 1)) (break))
    (set body (string body (r 1))))
  @{:method method :path path :headers headers :body body})

(defn- json-params [req]
  (def body (req :body))
  (if (or (nil? body) (empty? body))
    @{}
    (do
      (def r (protect (json/decode body)))
      (if (r 0) (u/keywordize (r 1)) @{}))))

(defn- cfg-for-ui [ctx]
  (def cfg (ctx :config))
  {:provider (string (or (cfg :provider) :openai))
   :model (or (cfg :model) "")
   :baseUrl (or (cfg :base-url) "")
   :hasKey (not (empty? (or (cfg :api-key) "")))
   :contextBudget (or (cfg :context-budget) 96000)
   :cwd (os/cwd)
   :maxSteps (or (cfg :max-steps) 64)})

(defn- events-for-ui [sess]
  (map (fn [ev]
         {:id (ev :id)
          :parent (ev :parent)
          :type (string (ev :type))
          :from (ev :from)
          :name (ev :name)
          :isError (if (ev :is-error) true false)
          :chars (length (or (ev :summary) ""))
          :preview (u/one-line (string (or (ev :content) "")) 90)})
       (sess :events)))

(defn- messages-for-ui [sess]
  (map (fn [m]
         {:role (string (m :role))
          :content (or (m :content) "")
          :name (m :name)
          :callId (m :call-id)
          :toolCalls (map (fn [tc] {:id (tc :id) :name (tc :name)
                                    :arguments (tc :arguments)})
                          (or (m :tool-calls) @[]))})
       (session/messages sess)))

(defn- state-payload [srv]
  (def a (srv :agent))
  (def sess (a :session))
  {:busy (srv :busy)
   :config (cfg-for-ui (srv :ctx))
   :session {:id (sess :id) :file (sess :file) :head (sess :head)
             :events (length (sess :events)) :usage (session/usage-totals sess)}
   :messages (messages-for-ui sess)
   :events (events-for-ui sess)})

(defn- snapshot-hook [srv]
  (fn [ctx tag payload fiber]
    (when (dyn :ontrop/web-debug) (eprint "hook " tag " armed=" (srv :arm-snapshot)))
    (when (and (= tag :tool/exec) (srv :arm-snapshot))
      (put srv :arm-snapshot false)
      (def r (protect (snap/take ctx fiber [tag payload]
                                 {:tag (string "web-" (os/time))})))
      (if (r 0)
        (broadcast srv {:type "snapshot"
                        :path ((r 1) :path)
                        :size ((r 1) :size)})
        (do
          (when (dyn :ontrop/web-debug) (eprint "snapshot failed: " (r 1)))
          (broadcast srv {:type "error" :message (string (r 1))}))))))

(defn- start-turn [srv text]
  (when (srv :busy) (error "a turn is already running"))
  (put srv :busy true)
  (def a (srv :agent))
  (broadcast srv {:type "status" :status "thinking"})
  (ev/go (fn []
           (def r (protect (agent/run a text {:on-effect (snapshot-hook srv)})))
           (put srv :busy false)
           (if (r 0)
             (broadcast srv {:type "turn-end"
                             :content (u/get-in (r 1) [:content] "")
                             :steps (u/get-in (r 1) [:steps] 0)
                             :stopped (string (u/get-in (r 1) [:stopped] :end-turn))})
             (broadcast srv {:type "error" :message (string (r 1))}))))
  true)

(defn- save-config! [srv params]
  (def cur (config/load-file))
  (def new @{})
  (eachp [k v] cur (put new k v))
  (when-let [p (params :provider)]
    (when (not (empty? p)) (put new :provider (keyword p))))
  (when-let [m (params :model)]
    (when (not (empty? m)) (put new :model m)))
  (when-let [b (params :baseUrl)]
    (when (not (empty? b)) (put new :base-url b)))
  (when-let [k (params :apiKey)]
    (when (not (empty? k)) (put new :api-key k)))
  (when-let [c (params :contextBudget)]
    (when (number? c) (put new :context-budget c)))
  (u/ensure-dir (paths/config-home))
  (u/write-file (config/config-path) (string (string/format "%j" new) "\n"))
  (protect (os/execute ["/bin/chmod" "600" (config/config-path)] :p))
  # live update: no restart needed
  (def live ((srv :ctx) :config))
  (eachp [k v] new (put live k v))
  {:ok true :config (cfg-for-ui (srv :ctx))})

(defn- sse [srv conn]
  (protect
   (ev/write conn (string "HTTP/1.1 200 OK\r\n"
                          "Content-Type: text/event-stream; charset=utf-8\r\n"
                          "Cache-Control: no-cache, no-transform\r\n"
                          "Connection: keep-alive\r\n"
                          "X-Accel-Buffering: no\r\n"
                          "Access-Control-Allow-Origin: *\r\n\r\n")))
  (protect (net/flush conn))
  (def ch (ev/chan 2048))
  (put srv :clients (array/concat (srv :clients) @[ch]))
  (defn send-frame [ev]
    (ev/write conn (string "data: " (json/encode ev) "\n\n"))
    (net/flush conn))
  (send-frame {:type "hello" :busy (srv :busy)})
  (var live true)
  (ev/go (fn []
           (while live
             (ev/sleep 20)
             (when live (protect (ev/give ch {:type "ping"}))))))
  (while live
    (def ev (ev/take ch))
    (if (nil? ev)
      (set live false)
      (do
        (def r (protect (send-frame ev)))
        (when (not (r 0)) (set live false)))))
  (put srv :clients (filter |(not= $ ch) (srv :clients)))
  (protect (net/close conn)))

(defn- route [srv req]
  (def path (req :path))
  (def method (req :method))
  (def params (json-params req))
  (cond
    (and (= method "get") (= path "/"))
    (respond (req :conn) 200 "text/html; charset=utf-8" assets/page)

    (= path "/favicon.ico")
    (respond (req :conn) 204 "text/plain" "")

    (and (= method "get") (= path "/events"))
    nil # handled by caller

    (and (= method "get") (= path "/api/state"))
    (respond-json (req :conn) 200 (state-payload srv))

    (and (= method "get") (= path "/api/session"))
    (do
      (def sess ((srv :agent) :session))
      (respond-json (req :conn) 200
                    {:id (sess :id)
                     :file (sess :file)
                     :head (sess :head)
                     :events (events-for-ui sess)
                     :messages (messages-for-ui sess)}))

    (and (= method "get") (= path "/api/config"))
    (respond-json (req :conn) 200 (cfg-for-ui (srv :ctx)))

    (and (= method "post") (= path "/api/config"))
    (respond-json (req :conn) 200 (save-config! srv params))

    (and (= method "post") (= path "/api/prompt"))
    (do
      (def text (or (params :prompt) ""))
      (if (empty? text)
        (respond-error (req :conn) 400 "prompt is empty")
        (do
          (def r (protect (start-turn srv text)))
          (if (r 0)
            (respond-json (req :conn) 200 {:ok true})
            (respond-error (req :conn) 400 (r 1))))))

    (and (= method "post") (= path "/api/steer"))
    (do
      (agent/steer (srv :agent) (or (params :text) ""))
      (respond-json (req :conn) 200 {:ok true :queued true}))

    (and (= method "post") (= path "/api/cancel"))
    (do
      (agent/cancel (srv :agent))
      (respond-json (req :conn) 200 {:ok true :cancelled true}))

    (and (= method "post") (= path "/api/fork"))
    (do
      (def ev (agent/fork (srv :agent) (params :id) (params :label)))
      (respond-json (req :conn) 200 {:ok true :id (ev :id)}))

    (and (= method "post") (= path "/api/rewind"))
    (do
      (def ev (agent/rewind (srv :agent) (params :id)))
      (respond-json (req :conn) 200 {:ok true :id (ev :id)}))

    (and (= method "post") (= path "/api/new"))
    (do
      (def a (srv :agent))
      (def fresh (session/make-session {}))
      (put fresh :file (agent/default-session-file (a :config)))
      (put (srv :ctx) :session fresh)
      (put a :session fresh)
      (session/append! fresh :meta {:key :cwd :value (os/cwd)})
      (session/save-session fresh)
      (broadcast srv {:type "info" :message (string "new session " (fresh :id))})
      (respond-json (req :conn) 200 {:ok true :id (fresh :id) :file (fresh :file)}))

    (and (= method "get") (= path "/api/lineage"))
    (respond-json (req :conn) 200 {:entries (evolve/lineage-list)})

    (and (= method "post") (= path "/api/evolve")
         (not (((srv :ctx) :state) :no-evolve)))
    (do
      (def r (protect
              (if-let [p (params :path)]
                (evolve/evolve-file! (srv :ctx) (u/expand-home p))
                (do
                  (def src (params :source))
                  (if (empty? src)
                    (error "evolve needs :source or :path")
                    (evolve/evolve! (srv :ctx)
                                    (evolve/eval-plugin-source src)))))))
      (if (r 0)
        (do
          (broadcast srv {:type "info"
                          :message (string "evolution: "
                                           (if (u/get-in (r 1) [:rejected])
                                             "rejected"
                                             (string "admitted " (or (u/get-in (r 1) [:entry :hash]) ""))))})
          (respond-json (req :conn) 200 {:ok true :result (r 1)}))
        (respond-error (req :conn) 400 (r 1))))

    (and (= method "post") (= path "/api/rollback")
         (not (((srv :ctx) :state) :no-evolve)))
    (do
      (def r (protect (evolve/rollback! (srv :ctx) (or (params :hash) ""))))
      (if (r 0)
        (respond-json (req :conn) 200 {:ok true :result (r 1)})
        (respond-error (req :conn) 400 (r 1))))

    (and (= method "get") (= path "/api/snapshots"))
    (respond-json (req :conn) 200
                  {:snapshots (map (fn [s] {:name (s :name) :path (s :path) :size (s :size)})
                                   (snap/list-snapshots))})

    (and (= method "post") (= path "/api/snapshot"))
    (do
      (put srv :arm-snapshot true)
      (respond-json (req :conn) 200 {:ok true :armed true}))

    (and (= method "post") (= path "/api/restore"))
    (do
      (def a (srv :agent))
      (put srv :busy true)
      (def r (protect
              (do
                (def opts @{:branch true :ui (srv :ui)})
                (when-let [v (params :value)] (put opts :value (u/keywordize v)))
                (agent/restore! a (or (params :path) "") opts))))
      (put srv :busy false)
      (if (r 0)
        (do
          (broadcast srv {:type "turn-end"
                          :content (u/get-in (r 1) [:content] "")
                          :steps (u/get-in (r 1) [:steps] 0)
                          :stopped "restored"})
          (respond-json (req :conn) 200 {:ok true :result (r 1)}))
        (respond-error (req :conn) 400 (r 1))))

    (and (= method "post") (= path "/api/shutdown"))
    (do
      (respond-json (req :conn) 200 {:ok true})
      (os/exit 0))

    :else (respond-error (req :conn) 404 (string "no route " method " " path))))

(defn- handle-connection [srv conn]
  (def req (protect (read-http conn)))
  (if (not (req 0))
    (protect (net/close conn))
    (do
      (def r (req 1))
      (put r :conn conn)
      (if (and (= "get" (r :method)) (= "/events" (r :path)))
        (sse srv conn)
        (do
          (def rr (protect (route srv r)))
          (when (not (rr 0))
            (protect (respond-error conn 500 (string "server error: " (rr 1))))
            (when (dyn :ontrop/web-debug)
              (eprint "web error: " (rr 1))
              (each fr (debug/stacktrace (fiber/new (fn [] nil)) 0) (eprint fr))))
          (protect (net/close conn)))))))

(defn- accept-loop [srv]
  (while true
    (def r (protect (net/accept (srv :server))))
    (when (r 0)
      (def conn (r 1))
      (ev/go (fn [] (handle-connection srv conn))))))

(defn start
  "Start the web console. opts: :port (default 7788), :host, :agent-opts."
  [&opt opts]
  (def opts (or opts @{}))
  (when (os/getenv "ONTROP_WEB_DEBUG") (setdyn :ontrop/web-debug true))
  (def srv @{:clients @[] :busy false :arm-snapshot false
             :port nil :host "127.0.0.1" :started (os/time)})
  (def ui-t (ui/make {:mode :json
                      :emit (fn [e] (broadcast srv e))}))
  (def a (agent/make-agent (merge {:ui ui-t} (or (opts :agent-opts) @{}))))
  (put srv :agent a)
  (put srv :ctx (a :ctx))
  (put srv :ui ui-t)
  (put srv :config (a :config))
  (def host (or (opts :host) "127.0.0.1"))
  (def server (net/listen host (or (opts :port) 7788)))
  (def [h p] (net/localname server))
  (put srv :server server)
  (put srv :host h)
  (put srv :port p)
  (ev/go (fn [] (accept-loop srv)))
  srv)

(defn url [srv]
  (string "http://" (srv :host) ":" (srv :port) "/"))

(defn stop [srv]
  (when-let [server (srv :server)]
    (protect (net/close server)))
  (each ch (srv :clients)
    (protect (ev/give ch nil)))
  true)
