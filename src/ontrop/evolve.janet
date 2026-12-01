# evolve.janet -- evidence-first self-evolution.
#
# Propose: a candidate plugin arrives as Janet source (an S-expression).
# Admit:   it is compiled in a scoped environment, mounted into a *candidate*
#          harness, and replayed against deterministic scenarios (mock model,
#          temp workspace). Every scenario must pass.
# Commit:  the source + evidence + parent hash are written to an immutable
#          lineage directory, then the live harness is hot-swapped.
# Rollback: any earlier entry can be remounted by hash prefix.

(import ./util :as u)
(import ./paths :as paths)
(import ./json :as json)
(import ./harness :as h)
(import ./session :as session)
(import ./config :as config)
(import ./ui :as ui)
(import ./effects :as effects)
(import ./loop :as loop)
(import ../plugins/core :as core)

(defn lineage-dir []
  (or (dyn :ontrop/lineage-dir)
      (os/getenv "ONTROP_LINEAGE_DIR")
      (paths/lineage)))

(defn- index-path [&opt dir]
  (string (or dir (lineage-dir)) "/index.janet"))

(defn- read-index [&opt dir]
  (def text (u/read-file (index-path dir)))
  (if (nil? text)
    @[]
    (do
      (def parsed (protect (parse text)))
      (if (parsed 0) (parsed 1) @[]))))

(defn- write-index [entries &opt dir]
  (u/ensure-dir (or dir (lineage-dir)))
  (u/write-file (index-path dir) (string (string/format "%j" entries) "\n"))
  entries)

(defn lineage-list [&opt dir]
  (read-index dir))

(defn- dissoc* [t]
  (def out @{})
  (eachp [k v] t
    (unless (= k :reasons) (put out k v)))
  out)

(defn lineage-entry [hash-or-name &opt dir]
  (def es (reverse (read-index dir)))
  (or (some |(when (= (string ($ :hash)) (string hash-or-name)) $) es)
      (some |(when (= (string ($ :name)) (string hash-or-name)) $) es)
      (some |(when (string/has-prefix? (string hash-or-name) (string ($ :hash))) $) es)))

# ---------------------------------------------------------------------------
# plugin source evaluation

(defn- plugin-env
  "The plugin authoring environment. A candidate gets the harness API as flat
  functions plus pure data/string helpers -- no os, file, net or ffi."
  []
  (def base (table/setproto @{} nil))
  (def cur (curenv))
  (eachp [sym v] {'add-tool h/add-tool
                  'handle h/handle
                  'intercept h/intercept
                  'provide h/provide
                  'service h/service
                  'tool h/tool
                  'tool-names h/tool-names
                  'tool-specs h/tool-specs
                  'loaded? h/loaded?
                  'mount-plugin h/mount
                  'unmount-plugin h/unmount
                  'plugins h/plugin-list
                  'describe h/describe
                  'get-in u/get-in
                  'truncate u/truncate
                  'content-hash u/content-hash
                  'time (fn [] (os/time))
                  'cwd (fn [] (os/cwd))
                  'string/format string/format 'string/slice string/slice
                  'string/split string/split 'string/join string/join
                  'string/find string/find 'string/replace-all string/replace-all
                  'string/has-prefix? string/has-prefix? 'string/has-suffix? string/has-suffix?
                  'string/trim string/trim 'string/repeat string/repeat
                  'map map 'filter filter 'reduce reduce 'count count
                  'keys keys 'values values 'pairs pairs 'eachp eachp
                  'array array 'table table 'buffer buffer
                  'put put 'get get 'length length 'type type 'merge merge
                  'error error 'protect protect 'assert assert 'not not
                  'number? number? 'string? string? 'table? table? 'array? array?
                  'json/encode json/encode 'json/decode json/decode
                  'sort sort 'sort-by sort-by 'empty? empty? 'nil? nil? 'string/lower string/ascii-lower 'string/upper string/ascii-upper
                  '+ + '- - '* * '/ / '% % '= = 'not= not= '< < '> > '<= <= '>= >= 'inc inc 'dec dec
                  'first first 'last last 'range range 'slice slice 'reverse reverse
                  'string string 'str string 'symbol symbol 'keyword keyword 'type type
                  'number? number? 'string? string? 'array? array? 'table? table?
                  'inc inc 'dec dec 'unless unless}
    (put base sym @{:value v}))
  (each sym ['defn 'fn 'do 'if 'when 'unless 'cond 'case 'match 'and 'or 'if-not
             '-> '->> 'def 'var 'set 'while 'for 'loop 'each 'when-let 'if-let 'short-fn]
    (when-let [b (get cur sym)] (put base sym b)))
  (table/setproto @{} base))

(defn eval-plugin-source
  "Compile and instantiate a plugin from source text. Returns the plugin table."
  [src]
  (def ast (protect (parse (string "(do\n" src "\n)"))))
  (unless (ast 0) (error (string "parse error: " (ast 1))))
  (def env (plugin-env))
  (def compiled (protect (compile (ast 1) env)))
  (unless (and (compiled 0) (function? (compiled 1)))
    (error (string "compile error: "
                   (let [e (if (compiled 0) (compiled 1) (compiled 1))]
                     (if (and (table? e) (e :error))
                       (string (e :error) " (line " (e :line) ")")
                       e)))))
  (def r (protect ((compiled 1))))
  (unless (r 0) (error (string "plugin setup failed: " (r 1))))
  (def plugin (r 1))
  (unless (and (table? plugin) (plugin :setup))
    (error "plugin source must evaluate to a table with :name and :setup"))
  (unless (plugin :name) (error "plugin has no :name"))
  (unless (plugin :source) (put plugin :source src))
  plugin)

(defn load-plugin-file [path]
  (def src (u/read-file path))
  (unless src (error (string "no such plugin file " path)))
  (def p (eval-plugin-source src))
  (put p :source (if (p :source) (p :source) src))
  p)

# ---------------------------------------------------------------------------
# deterministic scenarios

(defn scenario-scripts [ws]
  (def base-url (string "file://" ws))
  [{:name "read-tool"
    :files {"a.txt" "hello from ontrop\nsecond line\n"}
    :prompt "read a.txt and tell me the first line"
    :script @[{:content ""
               :tool-calls @[{:id "c1" :name "read" :arguments @{:path "a.txt"}}]}
              {:content "The first line is: hello from ontrop"}]
    :expect {:final-contains "hello from ontrop" :tools @["read"] :tool-ok true}}

   {:name "write-edit-tool"
    :files {}
    :prompt "create notes.txt with alpha, then rename alpha to beta"
    :script @[{:content ""
               :tool-calls @[{:id "c1" :name "write"
                              :arguments @{:path "notes.txt" :content "alpha\n"}}]}
              {:content ""
               :tool-calls @[{:id "c2" :name "edit"
                              :arguments @{:path "notes.txt" :old "alpha" :new "beta"}}]}
              {:content "done"}]
    :check (fn [ws] (= "beta\n" (u/read-file (string ws "/notes.txt"))))
    :expect {:final-contains "done" :tools @["write" "edit"] :tool-ok true}}

   {:name "bash-tool"
    :files {}
    :prompt "echo a marker through bash"
    :script @[{:content ""
               :tool-calls @[{:id "c1" :name "bash"
                              :arguments @{:command "echo marker-42"}}]}
              {:content "bash said marker-42"}]
    :expect {:final-contains "marker-42" :tools @["bash"] :tool-ok true
             :tool-output-contains "marker-42"}}

   {:name "sandbox-eval"
    :files {"data.txt" "4\n"}
    :prompt "use eval to sum 1..10"
    :script @[{:content ""
               :tool-calls @[{:id "c1" :name "eval"
                              :arguments @{:code "(reduce + 0 [1 2 3 4 5 6 7 8 9 10])"}}]}
              {:content "the sum is 55"}]
    :expect {:final-contains "55" :tools @["eval"] :tool-ok true :tool-output-contains "55"}}

   {:name "sandbox-isolation"
    :files {}
    :prompt "try to escape the sandbox"
    :script @[{:content ""
               :tool-calls @[{:id "c1" :name "eval"
                              :arguments @{:code "(os/exit 1)"}}]}
              {:content "the sandbox refused, as it should"}]
    :expect {:final-contains "refused" :tool-error true}}

   {:name "unknown-tool-recovers"
    :files {}
    :prompt "call a tool that does not exist"
    :script @[{:content ""
               :tool-calls @[{:id "c1" :name "teleport" :arguments @{}}]}
              {:content "that tool does not exist; recovered"}]
    :expect {:final-contains "recovered" :tool-error true}}

   {:name "context-and-system"
    :files {}
    :prompt "what is in your context?"
    :script @[(fn [opts]
                (def msgs (opts :messages))
                (def sys (if (empty? msgs) "" (or ((msgs 0) :content) "")))
                {:content (if (and (string/find "ontrop" sys)
                                   (string/find "Tools" sys)
                                   (string/find "read" sys))
                            "context-ok"
                            (string "context-missing:" (u/truncate sys 120)))})
              {:content "context-ok"}]
    :expect {:final-contains "context-ok"}}])

(defn- new-workspace [name]
  (def ws (string "/tmp/ontrop-eval-" (string/replace-all "/" "-" (string name))
                  "-" (math/floor (* 1000000 (math/random)))))
  (u/ensure-dir ws)
  ws)

(defn run-scenario
  "Run one scenario against a candidate plugin. Returns a result table."
  [candidate sc &opt baseline-cfg]
  (def ws (new-workspace (sc :name)))
  (def cfg (merge {:provider :mock
                   :model "mock"
                   :cwd ws
                   :max-steps 8
                   :context-budget 200000
                   :color false
                   :tool-output-limit 40000}
                  (or baseline-cfg @{})))
  (eachp [name content] (or (sc :files) @{})
    (u/write-file (string ws "/" name) content))
  (put cfg :mock-script (sc :script))
  (def ctx (h/make-harness))
  (put ctx :config cfg)
  (put ctx :ui (ui/null-ui))
  (put ctx :state @{:steer @[] :cancelled false :mock-index 0})
  (put ctx :session (session/make-session {:id (string "eval-" (sc :name))}))
  (def t0 (os/time))
  (def result
    (protect
      (do
        (h/mount ctx core/plugin)
        (when candidate (h/mount ctx candidate))
        (def fiber (fiber/new (fn [] (loop/loop-fn ctx (sc :prompt)))))
        (effects/run-fiber ctx fiber))))
  (def wall (math/floor (* 1000 (- (os/time) t0))))
  (def sess (ctx :session))
  (def used @[])
  (def tool-outs @[])
  (var tool-error false)
  (each ev (sess :events)
    (when (= :tool (ev :type))
      (array/push used (ev :name))
      (array/push tool-outs (string (or (ev :content) "")))
      (when (ev :is-error) (set tool-error true))))
  (def usage (session/usage-totals sess))
  (def reasons @[])
  (def exp (or (sc :expect) @{}))
  (when (not (result 0))
    (array/push reasons (string "crashed: " (result 1))))
  (def final (if (result 0) (string (or ((result 1) :content) "")) ""))
  (when (and (exp :final-contains) (not (string/find (exp :final-contains) final)))
    (array/push reasons (string "final text missing " (string/format "%j" (exp :final-contains))
                                ": " (u/one-line final 200))))
  (when-let [want (exp :tools)]
    (unless (deep= (array ;want) used)
      (array/push reasons (string "tools " (string/format "%j" used)
                                  " != " (string/format "%j" want)))))
  (when (exp :tool-output-contains)
    (unless (some |(string/find (exp :tool-output-contains) $) tool-outs)
      (array/push reasons (string "no tool output contained "
                                  (string/format "%j" (exp :tool-output-contains))))))
  (when (and (exp :tool-error) (not tool-error))
    (array/push reasons "expected a tool error, none occurred"))
  (when (and (exp :tool-ok) tool-error)
    (array/push reasons "a tool call failed but this scenario requires success"))
  (when (and (sc :check) (not ((sc :check) ws)))
    (array/push reasons "workspace check failed"))
  {:name (sc :name)
   :ok (empty? reasons)
   :reasons reasons
   :final final
   :tools used
   :tokens (+ (usage :in) (usage :out))
   :steps (length used)
   :wall-ms wall
   :workspace ws})

(defn- run-candidate-tests [candidate]
  (def out @[])
  (each t (or (candidate :tests) @[])
    (def ctx (h/make-harness))
    (put ctx :config {:provider :mock :model "mock" :color false})
    (put ctx :ui (ui/null-ui))
    (put ctx :state @{:steer @[] :cancelled false})
    (put ctx :session (session/make-session {:id "candidate-test"}))
    (def r
      (protect
        (do
          (h/mount ctx core/plugin)
          (h/mount ctx candidate)
          ((t :run) ctx))))
    (array/push out {:name (string "self:" (or (t :name) "test"))
                     :ok (and (r 0) (if (r 1) true false))
                     :reasons (if (r 0) @[] @[(string (r 1))])}))
  out)

(defn evaluate
  "Run every scenario against a candidate plugin table, then the candidate's
  own :tests assertions."
  [candidate &opt opts]
  (def opts (or opts @{}))
  (def results @[])
  (each sc (scenario-scripts "/tmp")
    (array/push results (run-scenario candidate sc (opts :config))))
  (def self-tests (if candidate (run-candidate-tests candidate) @[]))
  (def all (array/concat results self-tests))
  (def passed (count |($ :ok) all))
  @{:pass (= passed (length all))
    :passed passed
    :total (length all)
    :tokens (reduce (fn [acc r] (+ acc (or (r :tokens) 0))) 0 results)
    :results all
    :self-tests self-tests})

# ---------------------------------------------------------------------------
# admission + lineage

(defn- forbidden? [src]
  (def hits @[])
  (each pat ["(os/" "(file/" "(net/" "(ffi/" "(dofile" "(require" "(import" "(ev/" "(thread/"]
    (when (string/find pat src) (array/push hits pat)))
  hits)

(defn admit
  "Static checks + scenario evaluation. Returns an evidence table. A strategy
  handler may pass an already-computed :evaluation."
  [ctx plugin &opt evaluation]
  (def src (or (plugin :source) ""))
  (def bad (forbidden? src))
  (def reasons @[])
  (when (some |(= $ (plugin :name)) [:core :evolution :ui])
    (array/push reasons "candidate must not replace a kernel plugin"))
  (when (not (empty? bad))
    (array/push reasons (string "source uses forbidden capabilities: " (string/join bad ", "))))
  (def existing (get (ctx :plugins) (plugin :name)))
  (def dep-error
    (some (fn [d] (unless (or (= :core d) (h/loaded? ctx d))
                    (string "missing dependency " d)))
          (or (plugin :deps) @[])))
  (when dep-error (array/push reasons dep-error))
  (def evaluation (or evaluation
                      (if (empty? reasons)
                        (evaluate plugin)
                        @{:pass false :results @[] :passed 0 :total 0 :tokens 0})))
  (when (not (empty? reasons))
    (put evaluation :pass false))
  @{:plugin (plugin :name)
    :version (plugin :version)
    :hash (u/content-hash src)
    :parent (if existing
              (or (existing :hash) nil)
              ((fn []
                 (def e (lineage-entry (plugin :name)))
                 (if e (e :hash) nil))))
   :verdict (if (and (empty? reasons) (evaluation :pass)) :admitted :rejected)
   :reasons reasons
   :eval evaluation
   :static {:forbidden bad}
   :at (os/time)})

(defn commit!
  "Hot-swap first; only then persist the source, evidence and index entry.
  If persistence fails the previous plugin is remounted and the new lineage
  directory is removed, so memory and the ledger do not diverge."
  [ctx plugin evidence]
  (def name (plugin :name))
  (def old (get (ctx :plugins) name))
  (def dir (string (lineage-dir) "/" (evidence :hash)))
  (put plugin :hash (evidence :hash))
  (h/remount ctx plugin)
  (def entry {:hash (evidence :hash)
              :name (plugin :name)
              :version (plugin :version)
              :parent (evidence :parent)
              :verdict (evidence :verdict)
              :at (evidence :at)
              :pass (u/get-in evidence [:eval :pass])
              :passed (u/get-in evidence [:eval :passed])
              :total (u/get-in evidence [:eval :total])
              :tokens (u/get-in evidence [:eval :tokens])
              :note (plugin :description)})
  (def w
    (protect
      (do
        (u/ensure-dir dir)
        (u/write-file (string dir "/plugin.janet") (or (plugin :source) ""))
        (u/write-file (string dir "/evidence.janet")
                      (string (string/format "%j" (dissoc* evidence)) "\n"))
        (u/write-file (string dir "/meta.janet")
                      (string (string/format "%j" {:name (plugin :name)
                                                   :version (plugin :version)
                                                   :hash (evidence :hash)
                                                   :parent (evidence :parent)
                                                   :at (evidence :at)}) "\n"))
        (u/ensure-dir (lineage-dir))
        (write-index (array/concat (read-index) @[entry])))))
  (unless (w 0)
    (if old
      (protect (h/remount ctx old))
      (protect (h/unmount ctx name)))
    (protect (os/execute ["/bin/rm" "-rf" dir] :p))
    (error (string "lineage write failed after hot-swap: " (w 1))))
  {:entry entry :evidence evidence :dir dir})

(defn- default-propose [payload] (payload :plugin))
(defn- default-evaluate [payload] (evaluate (payload :plugin)))
(defn- default-admit [ctx payload] (admit ctx (payload :plugin) (payload :evaluation)))
(defn- default-select [payload]
  (if (= :admitted (u/get-in (payload :evidence) [:verdict])) :commit :reject))

(defn- strategy [ctx tag payload fallback]
  (if (h/handled? ctx tag)
    (h/dispatch ctx tag payload)
    (fallback payload)))

(defn mount-strategies [ctx]
  (h/handle ctx :evolve/propose (fn [p next c] (default-propose p)))
  (h/handle ctx :evolve/evaluate (fn [p next c] (default-evaluate p)))
  (h/handle ctx :evolve/admit (fn [p next c] (default-admit c p)))
  (h/handle ctx :evolve/select (fn [p next c] (default-select p)))
  nil)

(defn evolve!
  "Propose -> evaluate -> admit -> select -> commit. Each stage is an
  :evolve/* effect; the defaults below are the reference smoke policy."
  [ctx plugin]
  (def proposed
    (strategy ctx :evolve/propose {:plugin plugin} default-propose))
  (def evaluation
    (strategy ctx :evolve/evaluate {:plugin proposed} default-evaluate))
  (def evidence
    (strategy ctx :evolve/admit {:plugin proposed :evaluation evaluation}
              (fn [p] (default-admit ctx p))))
  (when (and (not= :admitted (evidence :verdict))
             (empty? (or (proposed :source) "")))
    (put evidence :reasons
         (array/concat (evidence :reasons) @["candidate has no source to commit"])))
  (def decision
    (strategy ctx :evolve/select {:plugin proposed :evidence evidence} default-select))
  (if (= :commit decision)
    (commit! ctx proposed evidence)
    {:rejected true :evidence evidence}))

(defn evolve-file! [ctx path]
  (def plugin (load-plugin-file path))
  (evolve! ctx plugin))

(defn rollback!
  "Hot-swap the live harness to an earlier lineage entry."
  [ctx hash-or-name]
  (def entry (lineage-entry hash-or-name))
  (unless entry (error (string "no lineage entry " hash-or-name)))
  (def src (u/read-file (string (lineage-dir) "/" (entry :hash) "/plugin.janet")))
  (unless src (error (string "lineage entry " (entry :hash) " has no source")))
  (def plugin (eval-plugin-source src))
  (h/remount ctx plugin)
  (def ev {:plugin (entry :name) :hash (entry :hash) :parent (entry :parent)
           :verdict :rolled-back :at (os/time) :note "manual rollback"})
  (def es (array/concat (read-index) @[ev]))
  (write-index es)
  {:rolled-back (entry :hash) :plugin (entry :name)})

# ---------------------------------------------------------------------------
# tools for the agent itself

(defn evolve-tool []
  {:name "evolve"
   :description "Propose a new plugin as Janet source. It is compiled, mounted into a candidate harness and replayed against deterministic scenarios; only if every scenario passes is it committed to the lineage and hot-swapped into this session. Returns the verdict and evidence."
   :parameters {:type "object"
                :properties {:source {:type "string"
                                      :description "Janet source evaluating to {:name :setup ...}"}
                             :intent {:type "string"}}
                :required @["source"]}
   :fn (fn [args ctx]
         (def plugin (eval-plugin-source (args :source)))
         (put plugin :source (args :source))
         (def r (evolve! ctx plugin))
         (json/encode {:plugin (plugin :name)
                       :hash (u/get-in r [:entry :hash])
                       :verdict (if (r :rejected) :rejected :admitted)
                       :reasons (u/get-in r [:evidence :reasons])
                       :eval (u/get-in r [:evidence :eval])}))})

(defn lineage-tool []
  {:name "lineage"
   :description "List committed self-evolution entries (hash, plugin, verdict, parent)."
   :parameters {:type "object" :properties @{}}
   :fn (fn [args ctx] (json/encode {:entries (lineage-list)}))})

(defn rollback-tool []
  {:name "rollback"
   :description "Hot-swap back to an earlier lineage entry by hash or plugin name."
   :parameters {:type "object"
                :properties {:hash {:type "string"}}
                :required @["hash"]}
   :fn (fn [args ctx] (json/encode (rollback! ctx (args :hash))))})

(defn mount [ctx]
  (mount-strategies ctx)
  (h/add-tool ctx (evolve-tool))
  (h/add-tool ctx (lineage-tool))
  (h/add-tool ctx (rollback-tool))
  nil)

(def plugin
  {:name :evolution
   :version 1
   :deps @[:core]
   :description "evidence-first self-evolution: propose, admit, commit, rollback"
   :setup mount})
