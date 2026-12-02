# mods/frontends/cli.janet -- extensible CLI subcommands via :cli/subcommands registry.

(import ../../kernel/util :as u)
(import ../../kernel/json :as json)
(import ../../kernel/core :as core)
(import ../../kernel/snapshot :as snapshot)
(import ../../kernel/mods :as mods)
(import ../core/config :as config)
(import ../core/session :as session)
(import ../core/sandbox :as sandbox)
(import ./setup :as setup)

(defn- fail [msg &opt code]
  (file/write stderr (string "ontrop: " msg "\n"))
  (file/flush stderr)
  (os/exit (or code 2)))

(defn- cmd-config [ctx _args]
  (def cfg (ctx :config))
  (def p (config/provider-name cfg))
  (def key (or (cfg :api-key) ""))
  (print (string "config:   " (config/config-path)))
  (print (string "provider: " p))
  (print (string "model:    " (or (cfg :model) "")))
  (print (string "base-url: " (or (cfg :base-url) "")))
  (print (string "api-key:  " (if (empty? key) "not set" "set")))
  (print (string "max-tok:  " (config/effective-max-tokens cfg ctx)))
  (print (string "ctx-budg: " (config/effective-context-budget cfg ctx)))
  (print (string "effort:   " (or (config/effective-effort cfg) "provider default")))
  (when (setup/needs? cfg)
    (print "")
    (print "run `ontrop setup` to configure a provider/key, or export ONTROP_API_KEY / OPENAI_API_KEY / ANTHROPIC_API_KEY.")))

(defn- cmd-sessions [_ctx _args]
  (def ss (session/list-sessions))
  (if (empty? ss)
    (print "no sessions in " (session/session-dir))
    (each s ss
      (def r (protect (session/summary (s :path))))
      (if (r 0)
        (print (string "  " ((r 1) :title) "  " (s :name) "  " (u/ago (s :mtime))
                       "  " ((r 1) :events) " events"))
        (print (string "  " (s :name) "  " (u/ago (s :mtime))))))))

(defn- cmd-tree [_ctx args]
  (def path (first args))
  (unless path (fail "usage: ontrop tree <session-file>"))
  (def sess (session/load-session path))
  (print (session/tree sess))
  (def usage (session/usage-totals sess))
  (print (string "messages: " (length (session/messages sess))
                 "  tokens in/out: " (usage :in) "/" (usage :out)
                 "  turns: " (usage :turns)
                 "  file: " path)))

(defn- cmd-sandbox [_ctx args]
  (def path (first args))
  (unless path (fail "usage: ontrop sandbox-exec <file.janet>"))
  (def code (u/read-file path))
  (unless code (fail (string "no such file " path)))
  (def res (sandbox/eval-code code))
  (print (json/encode res))
  (when (res :error) (os/exit 1)))

(defn- cmd-snapshots [_ctx _args]
  (def ss (snapshot/list-snapshots))
  (if (empty? ss)
    (print "no snapshots in " (snapshot/default-dir))
    (each s ss
      (print (string "  " (s :name) "  " (u/format-bytes (s :size)))))))

(defn- cmd-mods [_ctx _args]
  (def ms (mods/list-mods))
  (print "scopes: " (string/join (map string (core/active-scopes)) ", "))
  (if (empty? ms)
    (print "no saved mods in " (mods/mods-dir))
    (each m ms
      (print (string "  " (m :name)
                     (if (m :active) "  *active*" "")
                     "  " (u/format-bytes (m :size))
                     "  " (m :path))))))

(defn- mod-name-from-path [path]
  (def base (last (string/split "/" path)))
  (if (string/has-suffix? ".janet" base)
    (string/slice base 0 (- (length base) 6))
    base))

(defn- cmd-evolve [ctx args]
  (def path (first args))
  (unless path (fail "usage: ontrop evolve <mod-file.janet>"))
  (def src (u/read-file path))
  (unless src (fail (string "no such file " path)))
  (def mname (or (get args 1) (mod-name-from-path path)))
  (def r (mods/save-mod! ctx mname src))
  (if (r :ok)
    (pp r)
    (fail (string "evolve failed: " (r :error)) 1)))

(defn- cmd-rollback [ctx args]
  (def name (first args))
  (unless name (fail "usage: ontrop rollback <mod-name>"))
  (def r (protect (mods/rollback-mod! ctx name)))
  (if (r 0)
    (pp (r 1))
    (fail (string "rollback failed: " (r 1)) 1)))

(defn- cmd-disable [_ctx args]
  (def name (first args))
  (unless name (fail "usage: ontrop disable <mod-name>"))
  (def r (protect (mods/disable-mod! name)))
  (if (r 0)
    (pp (r 1))
    (fail (string "disable failed: " (r 1)) 1)))

(defn- cmd-setup [_ctx _args]
  (setup/run! {:force true}))

(defn init! [ctx]
  (core/reg/add! ctx :cli/subcommands {:name "sessions" :run cmd-sessions :summary "list sessions"} "sessions")
  (core/reg/add! ctx :cli/subcommands {:name "tree" :run cmd-tree :summary "print session tree"} "tree")
  (core/reg/add! ctx :cli/subcommands {:name "snapshots" :run cmd-snapshots :summary "list snapshots"} "snapshots")
  (core/reg/add! ctx :cli/subcommands {:name "sandbox-exec" :run cmd-sandbox :summary "run Janet file in sandbox"} "sandbox-exec")
  (core/reg/add! ctx :cli/subcommands {:name "mods" :run cmd-mods :summary "list active scopes & saved mods"} "mods")
  (core/reg/add! ctx :cli/subcommands {:name "evolve" :run cmd-evolve :summary "save & load a mod file"} "evolve")
  (core/reg/add! ctx :cli/subcommands {:name "rollback" :run cmd-rollback :summary "rollback a mod"} "rollback")
  (core/reg/add! ctx :cli/subcommands {:name "disable" :run cmd-disable :summary "disable a mod"} "disable")
  (core/reg/add! ctx :cli/subcommands {:name "setup" :run cmd-setup :summary "run setup wizard"} "setup")
  (core/reg/add! ctx :cli/subcommands {:name "config" :run cmd-config :summary "show resolved config"} "config")

  (core/handle ctx :app/start
               (fn [payload next ctx]
                 (def o (payload :opts))
                 (if-let [sub (o :sub)]
                   (if-let [entry (core/reg/get ctx :cli/subcommands sub)]
                     (do
                       (def f (if (function? entry) entry (entry :run)))
                       (f ctx (or (o :sub-args) @[])))
                     (fail (string "unknown command " sub)))
                   (next payload))))
  nil)
