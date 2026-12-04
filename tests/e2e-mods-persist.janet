
(import ./harness :as t)
(import ../src/kernel/util :as u)
(import ../src/kernel/sources :as sources)
(import ../src/kernel/core :as core)
(import ../src/main :as app)

(defn- run-cmd [cmd &opt stdin-text]
  (def p (os/spawn ["/bin/sh" "-c" cmd] :p {:in :pipe :out :pipe :err :out}))
  (when stdin-text (ev/write (p :in) stdin-text))
  (ev/close (p :in))
  (def out @"")
  (while true
    (def chunk (ev/read (p :out) 65536))
    (if (nil? chunk) (break) (buffer/push-string out chunk)))
  (def code (os/proc-wait p))
  {:code code :out (string out)})

(t/test "standalone binary in isolated /tmp reads embedded source & persists mods/*.janet across restarts"
  (fn []
    (def tmp (string "/tmp/ontrop-iso-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (u/ensure-dir tmp)
    (u/ensure-dir (string tmp "/mods"))
    (u/ensure-dir (string tmp "/sessions"))
    (os/execute ["/bin/cp" "build/ontrop" (string tmp "/ontrop")] :p)
    (def env-prefix (string "cd " (u/sh-quote tmp)
                            " && env -i HOME=" (u/sh-quote tmp)
                            " PATH=/usr/bin:/bin"
                            " ONTROP_SESSION_DIR=" (u/sh-quote (string tmp "/sessions"))
                            " ONTROP_MODS_DIR=" (u/sh-quote (string tmp "/mods"))
                            " ./ontrop "))

    (def s1 (run-cmd (string env-prefix "--provider mock --no-color --no-setup")
                     ", (find-source \"boot-load!\")\n/quit\n"))
    (t/eq 0 (s1 :code))
    (t/ok (string/find "kernel/mods.janet" (s1 :out)))

    (def p1 (run-cmd (string env-prefix "--provider echo --no-color --no-setup -p 'hi'")))
    (t/eq 0 (p1 :code))
    (t/ok (string/find "[echo provider]" (p1 :out)))

    (def mod-src-file (string tmp "/hello.janet"))
    (u/write-file mod-src-file
                  (string/join
                   @["(import ../../kernel/core :as core)"
                     "(let [xs @[1 2]]"
                     "  (array/push xs 3)"
                     "  (var total 0)"
                     "  (eachp [k v] {:a 10 :b 20} (+= total v))"
                     "  (core/reg/add! ctx :commands"
                     "    {:name \"hello\" :group \"agent\" :summary \"mod hello\""
                     "     :run (fn [c args] (string \"hello-from-mod:\" (length xs) \":\" total))}"
                     "    \"hello\"))"]
                   "\n"))
    (def ev1 (run-cmd (string env-prefix "evolve " (u/sh-quote mod-src-file) " hello")))
    (t/eq 0 (ev1 :code))
    (t/ok (string/find ":ok true" (ev1 :out)))
    (t/ok (= :file (os/stat (string tmp "/mods/hello.janet") :mode)))

    (def s2 (run-cmd (string env-prefix "--provider mock --no-color --no-setup")
                     "/hello\n/quit\n"))
    (t/eq 0 (s2 :code))
    (t/ok (string/find "hello-from-mod:3:30" (s2 :out)))

    (def s3 (run-cmd (string env-prefix "--safe --provider mock --no-color --no-setup")
                     "/hello\n/quit\n"))
    (t/eq 0 (s3 :code))
    (t/ok (string/find "unknown command /hello" (s3 :out)))

    (def dis (run-cmd (string env-prefix "disable hello")))
    (t/eq 0 (dis :code))
    (def s4 (run-cmd (string env-prefix "--provider mock --no-color --no-setup")
                     "/hello\n/quit\n"))
    (t/eq 0 (s4 :code))
    (t/ok (string/find "unknown command /hello" (s4 :out)))

    (u/write-file mod-src-file "(add-command! ctx {:name \"hello\" :run (fn [_ _] \"v2\")})")
    (run-cmd (string env-prefix "evolve " (u/sh-quote mod-src-file) " hello"))
    (u/write-file mod-src-file "(add-command! ctx {:name \"hello\" :run (fn [_ _] \"v3\")})")
    (run-cmd (string env-prefix "evolve " (u/sh-quote mod-src-file) " hello"))
    (def rb (run-cmd (string env-prefix "rollback hello")))
    (t/eq 0 (rb :code))
    (def s5 (run-cmd (string env-prefix "--provider mock --no-color --no-setup")
                     "/hello\n/quit\n"))
    (t/eq 0 (s5 :code))
    (t/ok (string/find "v2" (s5 :out)))

    (u/write-file mod-src-file "(add-command! ctx {:name \"hello\" :run (fn [_ _] \"v4\")})")
    (run-cmd (string env-prefix "evolve " (u/sh-quote mod-src-file) " hello"))
    (def s6 (run-cmd (string env-prefix "--provider mock --no-color --no-setup")
                     "/hello\n/disable hello\n/hello\n/quit\n"))
    (t/eq 0 (s6 :code))
    (t/ok (string/find "v4" (s6 :out)))
    (t/ok (string/find "disabled hello" (s6 :out)))
    (t/ok (string/find "unknown command /hello" (s6 :out)))
    (def s6b (run-cmd (string env-prefix "--provider mock --no-color --no-setup")
                      "/hello\n/quit\n"))
    (t/eq 0 (s6b :code))
    (t/ok (string/find "unknown command /hello" (s6b :out)))
    (def s6c (run-cmd (string env-prefix "--no-evolve --provider mock --no-color --no-setup")
                      "/disable hello\n/quit\n"))
    (t/eq 0 (s6c :code))
    (t/ok (string/find "unknown command /disable" (s6c :out)))

    (def home-only-prefix (string "cd " (u/sh-quote tmp)
                                  " && env -i HOME=" (u/sh-quote tmp)
                                  " PATH=/usr/bin:/bin ./ontrop "))
    (def hmod (string tmp "/home-only.janet"))
    (u/write-file hmod "(add-command! ctx {:name \"homeonly\" :run (fn [_ _] \"from-runtime-home\")})")
    (def hev (run-cmd (string home-only-prefix "evolve " (u/sh-quote hmod) " homeonly")))
    (t/eq 0 (hev :code))
    (t/ok (= :file (os/stat (string tmp "/.ontrop/mods/homeonly.janet") :mode)))
    (def hs (run-cmd (string home-only-prefix "--provider mock --no-color --no-setup")
                     "/homeonly\n/quit\n"))
    (t/eq 0 (hs :code))
    (t/ok (string/find "from-runtime-home" (hs :out)))

    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "sources/read gives helpful path hints; evolve supports :path, patch, reload; eval shares mods/*"
  (fn []
    (def tmp (string "/tmp/ontrop-evolve-ergo-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (u/ensure-dir (string tmp "/mods"))
    (u/ensure-dir (string tmp "/sessions"))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock} :safe true}))

    (def sr (protect (sources/read "src/repl/commands.janet")))
    (t/eq false (sr 0))
    (t/ok (string/find "mods/repl/commands.janet" (sr 1)))

    (def ext-file (string tmp "/ext-greeter.janet"))
    (u/write-file ext-file "(add-command! ctx {:name \"greet\" :run (fn [_ _] \"hi-v1\")})")
    (def ev-tool ((core/reg/get ctx :tools "evolve") :fn))
    (def r1 (ev-tool {:path ext-file :name "greeter"
                      :test "(not (nil? (reg/get ctx :commands \"greet\")))"} ctx))
    (t/ok (string/find "\"ok\":true" r1))
    (t/eq "hi-v1" (((core/reg/get ctx :commands "greet") :run) ctx @[]))

    (def r2 (ev-tool {:name "greeter" :old "hi-v1" :new "hi-v2"} ctx))
    (t/ok (string/find "\"ok\":true" r2))
    (t/eq "hi-v2" (((core/reg/get ctx :commands "greet") :run) ctx @[]))

    (u/write-file (string tmp "/mods/greeter.janet")
                  "(add-command! ctx {:name \"greet\" :run (fn [_ _] \"hi-v3\")})")
    (def r3 (ev-tool {:name "greeter"} ctx))
    (t/ok (string/find "\"ok\":true" r3))
    (t/eq "hi-v3" (((core/reg/get ctx :commands "greet") :run) ctx @[]))

    (def eval-tool ((core/reg/get ctx :tools "eval") :fn))
    (def evr (eval-tool {:code "(do (mods/load! \"greeter\") (length (mods/list)))"} ctx))
    (t/ok (string? evr))
    (t/ok (string/find "=> 1" evr))

    (var ui-leaks 0)
    (core/handle ctx :ui/tool-end (fn [_ _ _] (++ ui-leaks)))
    (core/handle ctx :ui/delta (fn [_ _ _] (++ ui-leaks)))
    (def vr (ev-tool {:name "verify-ok"
                      :source "(add-command! ctx {:name \"vok\" :run (fn [_ _] \"ok\")})"
                      :verify true}
                     ctx))
    (t/ok (string/find "\"ok\":true" vr))
    (t/ok (string/find "\"pass\":true" vr))
    (t/eq 0 ui-leaks)

    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "user mod with top-level defn/defun loads as live definitions"
  (fn []
    (def tmp (string "/tmp/ontrop-livemod-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (u/ensure-dir (string tmp "/mods"))
    (u/ensure-dir (string tmp "/sessions"))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock} :safe true}))

    (u/write-file (string tmp "/mods/livemod.janet")
                  (string/join
                   @["(defn greet [x] (string \"hello \" x))"
                     "(defun shout [x] (string \"HELLO \" (string/upper x)))"
                     "(add-command! ctx {:name \"livegreet\" :group \"agent\""
                     "                   :run (fn [_ _] (greet \"mod\"))})"]
                   "\n"))
    (def eval-tool ((core/reg/get ctx :tools "eval") :fn))
    (def loaded (eval-tool {:code "(do (mods/load! \"livemod\") (length (mods/list)))"} ctx))
    (t/ok (string? loaded))
    (t/ok (not (string/find "compile error" loaded)))
    (t/ok (some |(= $ 'livemod/greet) (core/list-fns)))

    (def run (fn [] (((core/reg/get ctx :commands "livegreet") :run) ctx @[])))
    (t/eq "hello mod" (run))
    (core/advice! 'livemod/greet (fn [orig x] (string "adv:" (orig x))))
    (t/eq "adv:hello mod" (run))
    (t/ok (some |(= $ 'shout) (core/list-fns)))
    (t/eq "HELLO MOD" (((core/fn-bindings) 'shout) "mod"))

    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/run "e2e-mods-persist")
