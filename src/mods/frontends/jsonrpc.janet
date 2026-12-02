# mods/frontends/jsonrpc.janet -- `--json` newline-delimited JSON-RPC frontend.

(import ../../kernel/util :as u)
(import ../../kernel/json :as json)
(import ../../kernel/core :as core)
(import ../../kernel/snapshot :as snapshot)
(import ../../kernel/mods :as mods)
(import ../core/session :as session)

(defn- json-reply [id &opt result error]
  (def msg (if error
             {:jsonrpc "2.0" :id id :error {:code -32000 :message (string error)}}
             {:jsonrpc "2.0" :id id :result result}))
  (file/write stdout (string (json/encode msg) "\n"))
  (file/flush stdout))

(defn- j [obj]
  (file/write stdout (string (json/encode (merge {:ts (os/time)} obj)) "\n"))
  (file/flush stdout))

(defn- input-pump [ch]
  (def proc (os/spawn ["/bin/cat"] :p {:out :pipe}))
  (ev/go (fn []
           (var pending "")
           (var running true)
           (while running
             (def chunk (protect (ev/read (proc :out) 4096)))
             (cond
               (not (chunk 0)) (set running false)
               (nil? (chunk 1)) (set running false)
               (do
                 (set pending (string pending (chunk 1)))
                 (var more true)
                 (while more
                   (def nl (string/find "\n" pending))
                   (if (nil? nl)
                     (set more false)
                     (do
                       (def line (string/slice pending 0 nl))
                       (set pending (string/slice pending (inc nl)))
                       (ev/give ch line)))))))
           (when (> (length pending) 0)
             (ev/give ch pending))
           (ev/give ch :ontrop/eof)))
  proc)

(defn run-json [ctx version]
  (def state (ctx :state))
  (put state :agent-running false)
  (def ch (ev/chan 64))
  (def input-proc (input-pump ch))
  (def sess (ctx :session))
  (json-reply 0 {:ready true :version version
                 :session (or (sess :file) "")
                 :session-id (sess :id)
                 :provider ((ctx :config) :provider)
                 :model ((ctx :config) :model)})
  (var running true)
  (while running
    (def line (ev/take ch))
    (if (or (nil? line) (= :ontrop/eof line))
      (set running false)
      (when (not (empty? (string/trim line)))
        (def req (protect (json/decode line)))
        (if (not (req 0))
          (json-reply 0 nil (string "bad json: " (req 1)))
          (do
            (def r (req 1))
            (def id (r "id"))
            (def method (r "method"))
            (def params (or (r "params") @{}))
            (case method
              "ping" (json-reply id {:pong true :version version})

              "prompt"
              (if (get state :agent-running)
                (json-reply id nil "a turn is already running; use steer or cancel")
                (do
                  (put state :agent-running true)
                  (ev/go (fn []
                           (def res (protect (core/dispatch ctx :agent/turn {:input (params "prompt")})))
                           (put state :agent-running false)
                           (if (res 0)
                             (json-reply id (res 1))
                             (json-reply id nil (res 1)))))))

              "steer" (do
                        (def q (or (state :steer) @[]))
                        (put state :steer q)
                        (array/push q (params "text"))
                        (json-reply id {:queued true}))

              "cancel" (do (put state :cancelled true) (json-reply id {:cancelled true}))

              "tree" (json-reply id {:tree (session/tree (ctx :session))})

              "history"
              (json-reply id {:messages (map (fn [m]
                                               {:role (string (m :role))
                                                :content (m :content)
                                                :tool-calls (m :tool-calls)})
                                             (session/messages (ctx :session)))})

              "fork" (json-reply id {:event (session/fork (ctx :session) (params "id") (params "label"))})

              "rewind" (json-reply id {:event (session/rewind (ctx :session) (params "id"))})

              "session"
              (do
                (def s (ctx :session))
                (json-reply id {:id (s :id)
                                :file (s :file)
                                :head (s :head)
                                :events (length (s :events))
                                :usage (session/usage-totals s)}))

              "snapshot"
              (do
                (def fiber (state :active-fiber))
                (if (nil? fiber)
                  (json-reply id nil "no active fiber")
                  (do
                    (def res (protect (snapshot/take ctx fiber (or (state :pending-effect) @[:none nil])
                                                     {:tag (params "tag")})))
                    (if (res 0) (json-reply id (res 1)) (json-reply id nil (res 1))))))

              "restore"
              (do
                (def ropts @{:branch true})
                (when-let [v (params "value")] (put ropts :value v))
                (def res (protect (do
                                    (def shot (snapshot/load (params "path")))
                                    (put ctx :session ((shot :ctx) :session))
                                    (snapshot/resume shot ropts))))
                (if (res 0) (json-reply id {:restored true :result (res 1)})
                    (json-reply id nil (res 1))))

              "mods" (json-reply id {:describe (core/describe ctx) :mods (mods/list-mods)})
              "plugins" (json-reply id {:describe (core/describe ctx) :mods (mods/list-mods)})

              "evolve"
              (do
                (def path (params "path"))
                (def src (u/read-file path))
                (def mname (or (params "name") (last (string/split "/" path))))
                (def res (protect (mods/save-mod! ctx mname src)))
                (if (res 0) (json-reply id (res 1)) (json-reply id nil (res 1))))

              "rollback"
              (do
                (def res (protect (mods/rollback-mod! ctx (or (params "name") (params "hash")))))
                (if (res 0) (json-reply id (res 1)) (json-reply id nil (res 1))))

              "shutdown" (do (json-reply id {:bye true}) (set running false))

              (json-reply id nil (string "unknown method " method))))))))
  (protect (os/proc-kill input-proc true))
  (print ""))

(defn init! [ctx]
  (core/handle ctx :ui/delta
               (fn [payload _next _ctx]
                 (def text (payload :text))
                 (when (and text (not (empty? text)))
                   (j {:type "text-delta" :text text}))))
  (core/handle ctx :ui/status
               (fn [payload _next _ctx]
                 (when-let [text (or (payload :status) (payload :text))]
                   (j {:type "status" :status (string text)}))))
  (core/handle ctx :ui/end-stream (fn [_ _ _] nil))
  (core/handle ctx :ui/tool-start
               (fn [payload _next _ctx]
                 (j {:type "tool-call" :name (payload :name)
                     :arguments (or (payload :arguments) (payload :args))})))
  (core/handle ctx :ui/tool-end
               (fn [payload _next _ctx]
                 (def result (or (payload :result) @{}))
                 (j {:type "tool-result" :name (payload :name)
                     :is-error (result :is-error)
                     :content (u/one-line (string (or (result :content) "")) 4000)})))
  (core/handle ctx :ui/info
               (fn [payload _next _ctx]
                 (j {:type "info" :message (string (or (payload :message) (payload :msg) ""))})))
  (core/handle ctx :ui/warn
               (fn [payload _next _ctx]
                 (j {:type "log" :level "warn" :message (string (or (payload :message) (payload :msg) ""))})))
  (core/handle ctx :ui/error
               (fn [payload _next _ctx]
                 (j {:type "error" :message (string (or (payload :message) (payload :msg) ""))})))

  (core/handle ctx :app/start
               (fn [payload next ctx]
                 (def o (payload :opts))
                 (if (= :json (o :mode))
                   (run-json ctx (payload :version))
                   (next payload))))
  nil)
