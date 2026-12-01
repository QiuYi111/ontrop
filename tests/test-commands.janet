(import ./harness :as t)
(import ../src/ontrop/agent :as agent)
(import ../src/ontrop/harness :as h)
(import ../src/ontrop/ui :as ui)
(import ../src/ontrop/session :as session)
(import ../src/ontrop/theme :as theme)

(theme/init! {:color false})

(defn- new-agent []
  (agent/make-agent {:overrides @{:provider :mock :model "mock"}
                     :ui (ui/null-ui)
                     :mock-script @[{:content "ok"}]}))

(defn- run [ctx name &opt args]
  (def c (h/command ctx name))
  (t/ok c (string "missing command " name))
  ((c :run) ctx (or args @[])))

(t/test "commands are registered and reversible"
  (fn []
    (def a (new-agent))
    (def ctx (a :ctx))
    (def names (h/command-names ctx))
    (t/ok (some |(= "tree" $) names))
    (t/ok (some |(= "quit" $) names))
    (t/ok (some |(= "ctx" $) names))
    (t/ok (some |(= "q" $) names) "alias registered")
    (h/unmount ctx :commands)
    (t/eq @[] (h/command-names ctx))
    (h/mount ctx {:name :commands
                  :deps @[:core]
                  :setup (fn [c] (h/register-command! c {:name "x" :run (fn [c a] "x")}) nil)})
    (t/eq @["x"] (h/command-names ctx))))

(t/test "help and tools respond with text"
  (fn []
    (def a (new-agent))
    (def ctx (a :ctx))
    (def help (run ctx "help"))
    (t/ok (string/find "执行态时间旅行" help))
    (t/ok (string/find "/ctx" help))
    (def tools (run ctx "tools"))
    (t/ok (string/find "read" tools))
    (def one (run ctx "help" @["ctx"]))
    (t/ok (string/find "上下文" one))))

(t/test "tree, session and ctx report state"
  (fn []
    (def a (new-agent))
    (def ctx (a :ctx))
    (t/ok (string/find "meta" (run ctx "tree")))
    (t/ok (string/find "tokens" (run ctx "session")))
    (def ctx-out (run ctx "ctx"))
    (t/ok (string/find "system" ctx-out))
    (t/ok (string/find "history" ctx-out))))

(t/test "model switches in-memory"
  (fn []
    (def a (new-agent))
    (def ctx (a :ctx))
    (def out (run ctx "model" @["other-model"]))
    (t/ok (string/find "other-model" out))
    (t/eq "other-model" ((ctx :config) :model))))

(t/test "steer queues into ctx state"
  (fn []
    (def a (new-agent))
    (def ctx (a :ctx))
    (run ctx "steer" @["read" "the" "docs"])
    (t/eq @["read the docs"] ((ctx :state) :steer))))

(t/test "bare resume asks the REPL for a picker"
  (fn []
    (def a (new-agent))
    (def r (run (a :ctx) "resume"))
    (t/eq :sessions (r :picker))))

(t/test "resume switches the live session and rename retitles it"
  (fn []
    (def path (string "/tmp/s_old-" (os/time) ".janetl"))
    (def old (session/make-session {:file path}))
    (session/append! old :user {:content "old task"})
    (session/save-session old)
    (def a (new-agent))
    (def ctx (a :ctx))
    (def r (run ctx "resume" @[path]))
    (t/ok (string/find "old task" r))
    (t/eq path ((ctx :session) :file))
    (t/eq (string/slice (last (string/split "/" path)) 0 (- (length (last (string/split "/" path))) 7)) ((ctx :session) :id))
    (t/eq "old task" (session/title (ctx :session)))
    (def r2 (run ctx "rename" @["Renamed"]))
    (t/ok (string/find "Renamed" r2))
    (t/eq "Renamed" (session/title (ctx :session)))
    (os/execute ["/bin/rm" "-f" path] :p)))

(t/test "quit returns the sentinel"
  (fn []
    (def a (new-agent))
    (t/eq :quit (run (a :ctx) "quit"))))

(t/test "snap arms the snapshot hook"
  (fn []
    (def a (new-agent))
    (def ctx (a :ctx))
    (run ctx "snap" @["tag1"])
    (t/eq "tag1" ((ctx :state) :snap-armed))))

(t/run "commands")
