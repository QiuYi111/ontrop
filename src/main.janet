# main.janet -- CLI: repl / print / json-rpc modes, session tools, sandbox exec.

(import ./jagent/util :as u)
(import ./jagent/json :as json)
(import ./jagent/config :as config)
(import ./jagent/session :as session)
(import ./jagent/ui :as ui)
(import ./jagent/agent :as agent)
(import ./jagent/sandbox :as sandbox)
(import ./jagent/harness :as h)
(import ./jagent/snapshot :as snapshot)
(import ./jagent/evolve :as evolve)
(import ./jagent/web :as web)

(def VERSION "0.1.0")

(def usage-text
  (string/join
   @[(string "jagent " VERSION " -- a Janet-native self-evolving agent")
     ""
     "usage: jagent [options] [prompt]"
     ""
     "modes"
     "  -p, --print <prompt>   one-shot, stream to stdout"
     "  -r, --repl             interactive REPL (default when stdin is a tty)"
     "      --json             newline-delimited JSON-RPC on stdio"
     ""
     "model"
     "      --provider <name>  openai | anthropic | mock | echo"
     "      --model <name>"
     "      --base-url <url>"
     "      --api-key <key>"
     "      --script <file>    mock provider response script (Janet array)"
     ""
     "agent"
     "      --config <file>    default ~/.jagent/config.janet"
     "      --session <file>   resume a session log"
     "      --cwd <dir>"
     "      --max-steps <n>"
     "      --no-color"
     "      --verbose"
     ""
     "subcommands"
     "  jagent sessions                 list saved sessions"
     "  jagent tree <session-file>      print a session tree"
     "  jagent snapshots                list execution-state snapshots"
     "  jagent sandbox-exec <file>      evaluate a file in the sandbox"
     "  jagent lineage [dir]            list evolution lineage"
     "  jagent evolve <plugin-file>     admit + commit a candidate plugin"
     "  jagent rollback <hash|name>     hot-swap back to an earlier lineage entry"
     "  jagent version"]
   "\n"))

(defn fail [msg &opt code]
  (ui/make {:mode :print :color false})
  (file/write stderr (string "jagent: " msg "\n"))
  (file/flush stderr)
  (os/exit (or code 2)))

(defn parse-args [argv]
  (def o @{:mode :repl :prompt nil :overrides @{} :sub nil :sub-args @[]})
  (var i 0)
  (while (< i (length argv))
    (def a (argv i))
    (defn next-arg [] (++ i) (def v (get argv i)) (unless v (fail (string a " needs a value"))) v)
    (cond
      (or (= a "-h") (= a "--help")) (do (print usage-text) (os/exit 0))
      (or (= a "-v") (= a "--version")) (do (print (string "jagent " VERSION)) (os/exit 0))
      (or (= a "-p") (= a "--print"))
      (do (put o :mode :print) (put o :prompt (next-arg)))
      (or (= a "-r") (= a "--repl")) (put o :mode :repl)
      (= a "--json") (put o :mode :json)
      (= a "--web") (put o :mode :web)
      (= a "--port") (put o :port (scan-number (next-arg)))
      (= a "--host") (put o :host (next-arg))
      (= a "--provider") (put (o :overrides) :provider (keyword (next-arg)))
      (= a "--model") (put (o :overrides) :model (next-arg))
      (= a "--base-url") (put (o :overrides) :base-url (next-arg))
      (= a "--api-key") (put (o :overrides) :api-key (next-arg))
      (= a "--script") (put o :script (next-arg))
      (= a "--config") (put o :config (next-arg))
      (= a "--session") (put o :session (next-arg))
      (= a "--cwd") (put (o :overrides) :cwd (next-arg))
      (= a "--max-steps") (put (o :overrides) :max-steps (scan-number (next-arg)))
      (= a "--no-color") (put (o :overrides) :color false)
      (= a "--color") (put (o :overrides) :color true)
      (= a "--verbose") (put (o :overrides) :verbose true)
      (= a "--")
      (do (++ i)
          (while (< i (length argv))
            (array/push (o :sub-args) (argv i))
            (++ i)))
      (string/has-prefix? "-" a) (fail (string "unknown option " a))
      (nil? (o :sub))
      (do
        (put o :sub a)
        (++ i)
        (while (< i (length argv))
          (array/push (o :sub-args) (argv i))
          (++ i)))
      (do (put o :prompt a) (put o :mode :print)))
    (++ i))
  o)

(defn load-script [path]
  (def text (u/read-file path))
  (unless text (fail (string "no such script " path)))
  (def parsed (protect (parse text)))
  (unless (parsed 0) (fail (string "cannot parse script: " (parsed 1))))
  (def script (parsed 1))
  (unless (array? script) (fail "mock script must be an array of responses"))
  script)

(defn make-cli-agent [o &opt mode]
  (def cfg-overrides (merge (o :overrides) @{}))
  (def ui-t (ui/make {:mode (or mode :print)
                      :color (if (nil? (cfg-overrides :color))
                               (and (not= :json mode) (not= false (cfg-overrides :color)))
                               (cfg-overrides :color))}))
  (def script (if (o :script) (load-script (o :script))))
  (def session-file (o :session))
  (when-let [cwd (cfg-overrides :cwd)] (os/cd (u/expand-home cwd)))
  (def a (agent/make-agent {:overrides cfg-overrides
                            :ui ui-t
                            :session-file session-file
                            :mock-script script}))
  (when (o :config) (put (a :ctx) :config (config/resolve (merge (config/load-file (o :config))
                                                                 (o :overrides)))))
  a)

# ---------------------------------------------------------------------------
# modes

(defn run-print [o]
  (def a (make-cli-agent o :print))
  (def ui-t ((a :ctx) :ui))
  (put ui-t :quiet? false)
  (def r (protect (agent/run a (o :prompt))))
  (when-let [ui-t ((a :ctx) :ui)] ((ui-t :end-stream)))
  (if (r 0)
    (do
      (file/write stderr (string (u/paint :dim "session: ")
                                 (or ((a :session) :file) "") "\n"))
      (file/flush stderr)
      (os/exit 0))
    (do
      (file/write stderr (string "error: " (r 1) "\n"))
      (file/flush stderr)
      (os/exit 1))))

(defn input-pump
  "Asynchronous line input without threads: /bin/cat inherits our stdin and
  writes lines to a pipe we can read with ev/read, so the event loop stays
  responsive while a turn is running. Lines typed mid-turn become steering
  messages; lines typed while idle become REPL input."
  [state ch &opt route]
  (def route (or route :repl))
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
                       (if (and (= route :repl) (get state :agent-running))
                         (array/push (get state :steer) line)
                         (ev/give ch line))))))))
           (when (> (length pending) 0)
             (if (and (= route :repl) (get state :agent-running))
               (array/push (get state :steer) pending)
               (ev/give ch pending)))
           (ev/give ch :jagent/eof)))
  proc)

(defn repl-help []
  (print
   (string/join
    @["commands:"
      "  /help                 this text"
      "  /quit                 exit"
      "  /tree                 session tree (branches marked *)"
      "  /fork <id> [label]    branch after event id"
      "  /rewind <id>          continue after event id (append-only)"
      "  /snapshot [tag]       marshal the suspended turn to ~/.jagent/snapshots"
      "  /restore <file>       resume a snapshot (fresh branch)"
      "  /lineage              evolution lineage"
      "  /evolve <file>        admit + hot-swap a candidate plugin"
      "  /rollback <hash>      hot-swap back"
      "  /plugins              mounted plugins"
      "  /tools                available tools"
      "  /session              current session info"
      "  /new                  start a new session"
      "  /steer <text>         queue a steering message for the running turn"
      "Anything else is sent to the agent. Type while it works to steer it."]
    "\n")))

(defn repl [o]
  (def a (make-cli-agent o :repl))
  (def ctx (a :ctx))
  (def ui-t (ctx :ui))
  (def state (ctx :state))
  (put state :agent-running false)
  (def ch (ev/chan 64))
  (def input-proc (input-pump state ch))
  ((ui-t :banner) (string "jagent " VERSION "  ·  " ((a :config) :provider)
                          " / " ((a :config) :model)))
  ((ui-t :info) (string "session " (or ((a :session) :file) "?")
                        "   cwd " (os/cwd)))
  ((ui-t :info) "type /help for commands; type while the agent runs to steer it")
  (var running true)
  (while running
    (file/write stdout "\n> ")
    (file/flush stdout)
    (def line (ev/take ch))
    (if (or (nil? line) (= :jagent/eof line))
      (set running false)
      (do
        (def text (string/trim line))
        (cond
          (empty? text) nil

          (= text "/quit") (set running false)

          (= text "/help") (repl-help)

          (= text "/tree") (print (agent/tree a))

          (= text "/session")
          (do
            (def s (a :session))
            (print (string "id: " (s :id) "\nfile: " (s :file)
                           "\nhead: " (s :head) "\nevents: " (length (s :events))))
            (pp (session/usage-totals s)))

          (= text "/tools") (print (string/join (h/tool-names ctx) "\n"))

          (= text "/plugins")
          (each p (h/plugin-list ctx)
            (print (string "  " (p :name) " v" (p :version) " " (or (p :hash) ""))))

          (= text "/new")
          (do
            (def fresh (session/make-session {}))
            (put fresh :file (agent/default-session-file (a :config)))
            (put ctx :session fresh)
            (put a :session fresh)
            (session/append! fresh :meta {:key :cwd :value (os/cwd)})
            (session/save-session fresh)
            (print (string "new session " (fresh :id) " at " (fresh :file))))

          (= text "/lineage")
          (each e (evolve/lineage-list)
            (print (string "  " (e :hash) "  " (e :name) "  " (e :verdict)
                           "  " (u/ago (or (e :created) (os/time))))))

          (string/has-prefix? "/fork " text)
          (do
            (def rest (string/slice text 6))
            (def parts (string/split " " rest))
            (def id (scan-number (first parts)))
            (unless id (print "usage: /fork <event-id> [label]"))
            (when id
              (print (string "forked after " id ": " (agent/fork a id (string/join (slice parts 1) " "))))
              (print (agent/tree a))))

          (string/has-prefix? "/rewind " text)
          (do
            (def id (scan-number (string/slice text 8)))
            (if id
              (do (agent/rewind a id) (print (agent/tree a)))
              (print "usage: /rewind <event-id>")))

          (string/has-prefix? "/snapshot" text)
          (do
            (def tag (string/trim (string/slice text 9)))
            (def r (protect (agent/snapshot! a (if (empty? tag) nil tag))))
            (if (r 0)
              (print (string "snapshot: " ((r 1) :path) " ("
                             ((r 1) :size) " bytes)"))
              (print (string "cannot snapshot now: " (r 1)))))

          (string/has-prefix? "/restore " text)
          (do
            (def path (string/trim (string/slice text 9)))
            (def r (protect (agent/restore! a path {:branch true})))
            (if (r 0)
              (do
                (print (string "restored " path))
                (print (u/safe-str (r 1))))
              (print (string "restore failed: " (r 1)))))

          (string/has-prefix? "/evolve " text)
          (do
            (def path (string/trim (string/slice text 8)))
            (def r (protect (evolve/evolve-file! ctx path)))
            (print (if (r 0) (u/safe-str (r 1)) (string "evolve failed: " (r 1)))))

          (string/has-prefix? "/rollback " text)
          (do
            (def id (string/trim (string/slice text 10)))
            (def r (protect (evolve/rollback! ctx id)))
            (print (if (r 0) (u/safe-str (r 1)) (string "rollback failed: " (r 1)))))

          (string/has-prefix? "/steer " text)
          (do (agent/steer a (string/slice text 7)) (print "queued steering message"))

          (string/has-prefix? "/" text) (print (string "unknown command " text " (try /help)"))

          (do
            (put state :agent-running true)
            (def r (protect (agent/run a text)))
            (put state :agent-running false)
            (when-let [ui-t (ctx :ui)] ((ui-t :end-stream)))
            (if (r 0)
              (let [res (r 1)]
                (when (get res :stopped)
                  (unless (= :end-turn (res :stopped))
                    ((ui-t :info) (string "stopped: " (res :stopped))))))
              ((ui-t :error) (string (r 1)))))))))
  (protect (os/proc-kill input-proc true))
  (print "bye"))

(defn web-mode [o]
  (def script (if (o :script) (load-script (o :script))))
  (def session-file (o :session))
  (when-let [cwd ((o :overrides) :cwd)] (os/cd (u/expand-home cwd)))
  (def started
    (protect
     (web/start
      {:port (or (o :port) 7788)
       :host (or (o :host) "127.0.0.1")
       :agent-opts {:overrides (o :overrides)
                    :session-file session-file
                    :mock-script script}})))
  (unless (started 0)
    (fail (string "cannot start web server: " (started 1)
                  " (is the port busy? try --port 0)")))
  (def srv (started 1))
  (print (string "jagent web console  " (web/url srv)))
  (print (string "  model " (u/get-in (srv :ctx) [:config :model])
                 " · session " (((srv :agent) :session) :id)))
  (print "  localhost only; ctrl-c to stop")
  (file/flush stdout)
  (ev/take (ev/chan)))

(defn json-reply [id &opt result error]
  (def msg (if error
             {:jsonrpc "2.0" :id id :error {:code -32000 :message (string error)}}
             {:jsonrpc "2.0" :id id :result result}))
  (file/write stdout (string (json/encode msg) "\n"))
  (file/flush stdout))

(defn json-mode [o]
  (def a (make-cli-agent o :json))
  (def ctx (a :ctx))
  (def state (ctx :state))
  (put state :agent-running false)
  (def ch (ev/chan 64))
  (def input-proc (input-pump state ch :json))
  (json-reply 0 {:ready true :version VERSION
                 :session (or ((a :session) :file) "")
                 :session-id ((a :session) :id)
                 :provider ((a :config) :provider)
                 :model ((a :config) :model)})
  (var running true)
  (while running
    (def line (ev/take ch))
    (if (or (nil? line) (= :jagent/eof line))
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
              "ping" (json-reply id {:pong true :version VERSION})

              "prompt"
              (do
                (if (get state :agent-running)
                  (json-reply id nil "a turn is already running; use steer or cancel")
                  (do
                    (put state :agent-running true)
                    (ev/go (fn []
                             (def res (protect (agent/run a (params "prompt"))))
                             (put state :agent-running false)
                             (if (res 0)
                               (json-reply id (res 1))
                               (json-reply id nil (res 1))))))))

              "steer" (do (agent/steer a (params "text")) (json-reply id {:queued true}))

              "cancel" (do (agent/cancel a) (json-reply id {:cancelled true}))

              "tree" (json-reply id {:tree (agent/tree a)})

              "history"
              (json-reply id {:messages (map (fn [m]
                                               {:role (string (m :role))
                                                :content (m :content)
                                                :tool-calls (m :tool-calls)})
                                             (agent/history a))})

              "fork" (json-reply id {:event (agent/fork a (params "id") (params "label"))})

              "rewind" (json-reply id {:event (agent/rewind a (params "id"))})

              "session"
              (json-reply id {:id ((a :session) :id)
                              :file ((a :session) :file)
                              :head ((a :session) :head)
                              :events (length ((a :session) :events))
                              :usage (session/usage-totals (a :session))})

              "snapshot"
              (do
                (def res (protect (agent/snapshot! a (params "tag"))))
                (if (res 0) (json-reply id (res 1)) (json-reply id nil (res 1))))

              "restore"
              (do
                (def ropts @{:branch true})
                (when-let [v (params "value")] (put ropts :value v))
                (def res (protect (agent/restore! a (params "path") ropts)))
                (if (res 0) (json-reply id {:restored true :result (res 1)})
                    (json-reply id nil (res 1))))

              "lineage" (json-reply id {:entries (evolve/lineage-list)})

              "evolve"
              (do
                (def res (protect (evolve/evolve-file! ctx (params "path"))))
                (if (res 0) (json-reply id (res 1)) (json-reply id nil (res 1))))

              "shutdown" (do (json-reply id {:bye true}) (set running false))

              (json-reply id nil (string "unknown method " method))))))))
  (print ""))

# ---------------------------------------------------------------------------
# subcommands

(defn cmd-sessions [args]
  (def ss (session/list-sessions))
  (if (empty? ss)
    (print "no sessions in " (session/session-dir))
    (each s ss
      (print (string "  " (s :name) "  " (u/ago (s :mtime)))))))

(defn cmd-tree [args]
  (def path (first args))
  (unless path (fail "usage: jagent tree <session-file>"))
  (def sess (session/load-session path))
  (print (session/tree sess))
  (def usage (session/usage-totals sess))
  (print (string "messages: " (length (session/messages sess))
                 "  tokens in/out: " (usage :in) "/" (usage :out)
                 "  turns: " (usage :turns)
                 "  file: " path)))

(defn cmd-sandbox [args]
  (def path (first args))
  (unless path (fail "usage: jagent sandbox-exec <file.janet>"))
  (def code (u/read-file path))
  (unless code (fail (string "no such file " path)))
  (def res (sandbox/eval-code code))
  (print (json/encode res))
  (when (res :error) (os/exit 1)))

(defn cmd-snapshots [args]
  (def ss (snapshot/list-snapshots))
  (if (empty? ss)
    (print "no snapshots in " (snapshot/default-dir))
    (each s ss
      (print (string "  " (s :name) "  " (u/format-bytes (s :size)))))))

(defn cmd-lineage [args]
  (def es (evolve/lineage-list (first args)))
  (if (empty? es)
    (print "empty lineage")
    (each e es
      (print (string "  " (e :hash) "  " (e :name) "  " (e :verdict) "  "
                     (or (e :note) ""))))))

(defn cmd-evolve [args]
  (def path (first args))
  (unless path (fail "usage: jagent evolve <plugin-file>"))
  (def o (parse-args @["--no-color"]))
  (def a (make-cli-agent o :print))
  (def ctx (a :ctx))
  (def r (protect (evolve/evolve-file! ctx path)))
  (if (r 0)
    (do (pp (r 1)) (os/exit 0))
    (do (print (string "evolve failed: " (r 1))) (os/exit 1))))

(defn cmd-rollback [args]
  (def id (first args))
  (unless id (fail "usage: jagent rollback <hash|name>"))
  (def o (parse-args @["--no-color"]))
  (def a (make-cli-agent o :print))
  (def r (protect (evolve/rollback! (a :ctx) id)))
  (if (r 0) (do (pp (r 1)) (os/exit 0))
      (do (print (string "rollback failed: " (r 1))) (os/exit 1))))

(defn main [& args]
  # Depending on how we were launched, Janet hands main either the script path
  # plus argv (dev: `janet src/main.janet ...`) or nothing (jpm-built binary,
  # where argv lives in (dyn :args)). Normalize both.
  (def cf (dyn :current-file))
  (def raw (if (or (empty? args) (and (nil? (first args))))
             (or (dyn :args) @[])
             args))
  (def argv
    (if (and (> (length raw) 0)
             (string? (raw 0))
             (or (= (raw 0) cf)
                 (= (raw 0) (dyn :executable))
                 (and (string/has-suffix? ".janet" (raw 0))
                      (os/stat (raw 0) :mode))))
      (slice raw 1)
      raw))
  (def o (parse-args argv))
  (when-let [cfg-path (o :config)]
    (setdyn :jagent/config (u/expand-home cfg-path)))
  (case (o :sub)
    "sessions" (cmd-sessions (o :sub-args))
    "tree" (cmd-tree (o :sub-args))
    "snapshots" (cmd-snapshots (o :sub-args))
    "sandbox-exec" (cmd-sandbox (o :sub-args))
    "lineage" (cmd-lineage (o :sub-args))
    "evolve" (cmd-evolve (o :sub-args))
    "rollback" (cmd-rollback (o :sub-args))
    "web" (web-mode (merge o {:mode :web}))
    "version" (print (string "jagent " VERSION))
    "help" (print usage-text)
    (case (o :mode)
      :print (if (o :prompt) (run-print o) (print usage-text))
      :json (json-mode o)
      :web (web-mode o)
      :repl (if (o :prompt) (run-print o) (repl o))
      (repl o))))
