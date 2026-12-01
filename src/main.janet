# main.janet -- CLI: repl / print / json-rpc modes, session tools, sandbox exec.

(import ./ontrop/util :as u)
(import ./ontrop/json :as json)
(import ./ontrop/config :as config)
(import ./ontrop/session :as session)
(import ./ontrop/ui :as ui)
(import ./ontrop/agent :as agent)
(import ./ontrop/sandbox :as sandbox)
(import ./ontrop/harness :as h)
(import ./ontrop/snapshot :as snapshot)
(import ./ontrop/evolve :as evolve)
(import ./ontrop/web :as web)
(import ./ontrop/repl :as repl)
(import ./ontrop/setup :as setup)
(import ./ontrop/term :as term)

(def VERSION "0.3.9")

(def usage-text
  (string/join
   @[(string "ontrop " VERSION " -- a Janet-native self-evolving agent")
     ""
     "usage: ontrop [options] [prompt]"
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
     "      --api-key <key>
      --effort <level>   off | low | medium | high | max
      --ipv4             force curl to use IPv4 (flaky IPv6 routes)
      --no-proxy         bypass HTTP(S) proxies for the gateway"
     "      --script <file>    mock provider response script (Janet array)"
     ""
     "agent"
     "      --config <file>    default ~/.ontrop/config.janet"
     "      --session <file>   resume a session log
      --resume [id]      continue the latest session (or one id/prefix/path)"
     "      --cwd <dir>"
     "      --max-steps <n>"
     "      --no-color"
     "      --no-setup         never prompt for a model key on first run
      --no-evolve        read-only: no evolve tools, lineage or hot-swap"
     "      --verbose"
     ""
     "subcommands"
     "  ontrop sessions                 list saved sessions"
     "  ontrop tree <session-file>      print a session tree"
     "  ontrop snapshots                list execution-state snapshots"
     "  ontrop sandbox-exec <file>      evaluate a file in the sandbox"
     "  ontrop lineage [dir]            list evolution lineage"
     "  ontrop evolve <plugin-file>     admit + commit a candidate plugin"
     "  ontrop rollback <hash|name>     hot-swap back to an earlier lineage entry"
     "  ontrop setup                    configure provider/model/api key"
     "  ontrop config                   show resolved model configuration"
     "  ontrop web [--port n]           local web console"
     "  ontrop version"]
   "\n"))

(defn fail [msg &opt code]
  (ui/make {:mode :print :color false})
  (file/write stderr (string "ontrop: " msg "\n"))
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
      (or (= a "-v") (= a "--version")) (do (print (string "ontrop " VERSION)) (os/exit 0))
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
      (= a "--effort") (put (o :overrides) :effort (keyword (next-arg)))
      (= a "--ipv4") (put (o :overrides) :ipv4 true)
      (= a "--no-proxy") (put (o :overrides) :no-proxy true)
      (= a "--resume")
      (do
        (def nxt (get argv (inc i)))
        (if (and nxt (not (string/has-prefix? "-" nxt)))
          (do (put o :resume nxt) (++ i))
          (put o :resume :latest)))
      (= a "--script") (put o :script (next-arg))
      (= a "--config") (put o :config (next-arg))
      (= a "--session") (put o :session (next-arg))
      (= a "--cwd") (put (o :overrides) :cwd (next-arg))
      (= a "--max-steps") (put (o :overrides) :max-steps (scan-number (next-arg)))
      (= a "--no-color") (put (o :overrides) :color false)
      (= a "--no-setup") (put o :no-setup true)
      (= a "--no-evolve") (put o :no-evolve true)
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

(defn- session-file-for [o]
  (or (o :session)
      (when (o :resume)
        (def spec (if (= :latest (o :resume)) nil (o :resume)))
        (def p (session/resolve-session spec))
        (unless p
          (fail (string "no session found for --resume "
                        (if (= :latest (o :resume)) "latest" (o :resume)))))
        p)))

(defn make-cli-agent [o &opt mode]
  (def cfg-overrides (merge (o :overrides) @{}))
  (def ui-t (ui/make {:mode (or mode :print)
                      :color (if (nil? (cfg-overrides :color))
                               (and (not= :json mode) (not= false (cfg-overrides :color)))
                               (cfg-overrides :color))}))
  (def script (if (o :script) (load-script (o :script))))
  (def session-file (session-file-for o))
  (when-let [cwd (cfg-overrides :cwd)] (os/cd (u/expand-home cwd)))
  (def a (agent/make-agent {:overrides cfg-overrides
                            :evolution (not (o :no-evolve))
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
           (ev/give ch :ontrop/eof)))
  proc)

(defn maybe-setup! [o]
  (when (and (term/tty?)
             (not (o :no-setup))
             (not (os/getenv "ONTROP_NO_SETUP"))
             (setup/needs? (config/resolve (o :overrides))))
    (def r (protect (setup/run!)))
    (unless (r 0)
      (print (string "setup skipped: " (r 1))))))

(defn repl-mode [o]
  (def script (if (o :script) (load-script (o :script))))
  (def session-file (session-file-for o))
  (when-let [cwd ((o :overrides) :cwd)] (os/cd (u/expand-home cwd)))
  (maybe-setup! o)
  (repl/run {:agent-opts {:overrides (o :overrides)
                          :evolution (not (o :no-evolve))
                          :session-file session-file
                          :mock-script script}}))

(defn web-mode [o]
  (def script (if (o :script) (load-script (o :script))))
  (def session-file (session-file-for o))
  (when-let [cwd ((o :overrides) :cwd)] (os/cd (u/expand-home cwd)))
  (def started
    (protect
     (web/start
      {:port (or (o :port) 7788)
       :host (or (o :host) "127.0.0.1")
       :agent-opts {:overrides (o :overrides)
                    :evolution (not (o :no-evolve))
                    :session-file session-file
                    :mock-script script}})))
  (unless (started 0)
    (fail (string "cannot start web server: " (started 1)
                  " (is the port busy? try --port 0)")))
  (def srv (started 1))
  (print (string "ontrop web console  " (web/url srv)))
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

(defn cmd-config [o]
  (def cfg (config/resolve (o :overrides)))
  (def p (config/provider-name cfg))
  (def key (or (cfg :api-key) ""))
  (print (string "config:   " (config/config-path)))
  (print (string "provider: " p))
  (print (string "model:    " (or (cfg :model) "")))
  (print (string "base-url: " (or (cfg :base-url) "")))
  (print (string "api-key:  " (if (empty? key) "not set" "set")))
  (print (string "max-tok:  " (config/effective-max-tokens cfg)))
  (print (string "effort:   " (or (config/effective-effort cfg) "provider default")))
  (when (setup/needs? cfg)
    (print "")
    (print "run `ontrop setup` to configure a provider/key, or export OPENAI_API_KEY / ANTHROPIC_API_KEY.")))

(defn cmd-sessions [args]
  (def ss (session/list-sessions))
  (if (empty? ss)
    (print "no sessions in " (session/session-dir))
    (each s ss
      (def r (protect (session/summary (s :path))))
      (if r
        (print (string "  " ((r 1) :title) "  " (s :name) "  " (u/ago (s :mtime))
                       "  " ((r 1) :events) " events"))
        (print (string "  " (s :name) "  " (u/ago (s :mtime))))))))

(defn cmd-tree [args]
  (def path (first args))
  (unless path (fail "usage: ontrop tree <session-file>"))
  (def sess (session/load-session path))
  (print (session/tree sess))
  (def usage (session/usage-totals sess))
  (print (string "messages: " (length (session/messages sess))
                 "  tokens in/out: " (usage :in) "/" (usage :out)
                 "  turns: " (usage :turns)
                 "  file: " path)))

(defn cmd-sandbox [args]
  (def path (first args))
  (unless path (fail "usage: ontrop sandbox-exec <file.janet>"))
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
  (unless path (fail "usage: ontrop evolve <plugin-file>"))
  (def o (parse-args @["--no-color"]))
  (def a (make-cli-agent o :print))
  (def ctx (a :ctx))
  (def r (protect (evolve/evolve-file! ctx path)))
  (if (r 0)
    (do (pp (r 1)) (os/exit 0))
    (do (print (string "evolve failed: " (r 1))) (os/exit 1))))

(defn cmd-rollback [args]
  (def id (first args))
  (unless id (fail "usage: ontrop rollback <hash|name>"))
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
    (setdyn :ontrop/config (u/expand-home cfg-path)))
  (case (o :sub)
    "sessions" (cmd-sessions (o :sub-args))
    "tree" (cmd-tree (o :sub-args))
    "snapshots" (cmd-snapshots (o :sub-args))
    "sandbox-exec" (cmd-sandbox (o :sub-args))
    "lineage" (cmd-lineage (o :sub-args))
    "evolve" (cmd-evolve (o :sub-args))
    "rollback" (cmd-rollback (o :sub-args))
    "web" (web-mode (merge o {:mode :web}))
    "setup" (setup/run! {:force true})
    "config" (cmd-config o)
    "version" (print (string "ontrop " VERSION))
    "help" (print usage-text)
    (case (o :mode)
      :print (if (o :prompt) (run-print o) (print usage-text))
      :json (json-mode o)
      :web (web-mode o)
      :repl (if (o :prompt) (run-print o) (repl-mode o))
      (repl o))))
