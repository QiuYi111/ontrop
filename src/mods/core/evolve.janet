
(import ../../kernel/util :as u)
(import ../../kernel/json :as json)
(import ../../kernel/core :as core)
(import ../../kernel/effects :as effects)
(import ../../kernel/sources :as sources)
(import ../../kernel/mods :as mods)
(import ./session :as session)
(import ./agent-loop :as agent-loop)

(defn scenario-scripts []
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
               :tool-calls @[{:id "c1" :name "write" :arguments @{:path "notes.txt" :content "alpha\n"}}]}
              {:content ""
               :tool-calls @[{:id "c2" :name "edit" :arguments @{:path "notes.txt" :old "alpha" :new "beta"}}]}
              {:content "done"}]
    :check (fn [ws] (= "beta\n" (u/read-file (string ws "/notes.txt"))))
    :expect {:final-contains "done" :tools @["write" "edit"] :tool-ok true}}

   {:name "bash-tool"
    :files {}
    :prompt "echo a marker through bash"
    :script @[{:content ""
               :tool-calls @[{:id "c1" :name "bash" :arguments @{:command "echo marker-42"}}]}
              {:content "bash said marker-42"}]
    :expect {:final-contains "marker-42" :tools @["bash"] :tool-ok true :tool-output-contains "marker-42"}}

   {:name "eval-full-janet"
    :files {}
    :prompt "use eval with let and short-fn"
    :script @[{:content ""
               :tool-calls @[{:id "c1" :name "eval" :arguments @{:code "(let [xs (map |(+ $ 1) [1 2 3])] (reduce + 0 xs))"}}]}
              {:content "the sum is 9"}]
    :expect {:final-contains "9" :tools @["eval"] :tool-ok true :tool-output-contains "9"}}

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
                (def has-read (some |(= "read" ($ :name)) (or (opts :tools) @[])))
                {:content (if (and (string/find "ontrop" sys)
                                   (string/find "Environment" sys)
                                   has-read)
                            "context-ok"
                            (string "context-missing:" (u/truncate sys 120)))})
              {:content "context-ok"}]
    :expect {:final-contains "context-ok"}}])

(defn- rm-rf
  [path]
  (def mode (os/stat path :mode))
  (cond
    (= :file mode) (protect (os/rm path))
    (= :directory mode)
    (do
      (each entry (os/dir path)
        (unless (or (= "." entry) (= ".." entry))
          (rm-rf (string path "/" entry))))
      (protect (os/rm path)))
    nil)
  nil)

(defn- new-workspace [name]
  (def ws (string "/tmp/ontrop-eval-" (string/replace-all "/" "-" (string name))
                  "-" (os/time) "-" (math/floor (* 1000000 (math/random)))))
  (u/ensure-dir ws)
  ws)

(defn run-scenario [base-ctx sc]
  (def ws (new-workspace (sc :name)))
  (def ctx (core/clone-ctx base-ctx))
  (each k (keys (ctx :handlers))
    (when (string/has-prefix? "ui/" (string k))
      (put (ctx :handlers) k nil)))
  (def cfg (merge (ctx :config)
                  {:provider :mock :model "mock" :cwd ws :max-steps 8
                   :context-budget 200000 :color false :tool-output-limit 40000
                   :mock-script (sc :script)}))
  (put ctx :config cfg)
  (put ctx :state (merge (ctx :state) @{:steer @[] :cancelled false :mock-index 0}))
  (put ctx :session (session/make-session {:id (string "eval-" (sc :name))}))
  (eachp [name content] (or (sc :files) @{})
    (u/write-file (string ws "/" name) content))
  (def result
    (protect
      (effects/run-fiber ctx (fiber/new (fn [] (agent-loop/loop-fn ctx (sc :prompt)))))))
  (def sess (ctx :session))
  (def used @[])
  (def tool-outs @[])
  (var tool-error false)
  (each ev (sess :events)
    (when (= :tool (ev :type))
      (array/push used (ev :name))
      (array/push tool-outs (string (or (ev :content) "")))
      (when (ev :is-error) (set tool-error true))))
  (def reasons @[])
  (def exp (or (sc :expect) @{}))
  (when (not (result 0)) (array/push reasons (string "crashed: " (result 1))))
  (def final (if (result 0) (string (or ((result 1) :content) "")) ""))
  (when (and (exp :final-contains) (not (string/find (exp :final-contains) final)))
    (array/push reasons (string "final text missing " (exp :final-contains))))
  (when-let [want (exp :tools)]
    (unless (deep= (array ;want) used)
      (array/push reasons (string "tools " (string/format "%j" used) " != " (string/format "%j" want)))))
  (when (exp :tool-output-contains)
    (unless (some |(string/find (exp :tool-output-contains) $) tool-outs)
      (array/push reasons "missing tool output")))
  (when (and (exp :tool-error) (not tool-error)) (array/push reasons "expected tool error"))
  (when (and (exp :tool-ok) tool-error) (array/push reasons "unexpected tool error"))
  (when (and (sc :check) (not ((sc :check) ws))) (array/push reasons "workspace check failed"))
  (rm-rf ws)
  {:name (sc :name) :ok (empty? reasons) :reasons reasons})

(defn evaluate [base-ctx]
  (def results (map |(run-scenario base-ctx $) (scenario-scripts)))
  (def passed (count |($ :ok) results))
  @{:pass (= passed (length results)) :passed passed :total (length results) :results results})

(defn- default-mod-name [target]
  (def base (last (string/split "/" target)))
  (string "patch-" (if (string/has-suffix? ".janet" base)
                     (string/slice base 0 (- (length base) 6))
                     base)))

(defn- apply-patch [src old new]
  (unless (string/find old src)
    (error "old text not found in target source"))
  (def first-idx (string/find old src))
  (when (string/find old src (+ first-idx (length old)))
    (error "old text matched multiple locations; provide more context"))
  (string (string/slice src 0 first-idx) new (string/slice src (+ first-idx (length old)))))

(defn- resolve-source [args mname]
  (cond
    (args :source) (args :source)
    (args :path)
    (let [fp (u/expand-home (args :path))
          src (u/read-file fp)]
      (unless src (error (string "no such file: " fp)))
      src)
    (args :target)
    (do
      (def target (args :target))
      (def cur-path (mods/mod-path mname))
      (var base (if (= :file (u/stat cur-path :mode))
                  (u/read-file cur-path)
                  (sources/read target)))
      (if-let [edits (args :edits)]
        (each e edits (set base (apply-patch base (e :old) (e :new))))
        (if (and (args :old) (args :new))
          (set base (apply-patch base (args :old) (args :new)))
          (error "evolve with :target requires :old/:new or :edits")))
      base)
    (or (args :edits) (and (args :old) (args :new)))
    (do
      (def cur-path (mods/mod-path mname))
      (var base (u/read-file cur-path))
      (unless base (error (string "no existing mod to patch: " cur-path)))
      (if-let [edits (args :edits)]
        (each e edits (set base (apply-patch base (e :old) (e :new))))
        (set base (apply-patch base (args :old) (args :new))))
      base)
    (args :name)
    (do
      (def cur-path (mods/mod-path mname))
      (def src (u/read-file cur-path))
      (unless src (error (string "evolve needs :source, :path, or an existing mod at " cur-path)))
      src)
    (error "evolve requires :source, :path, :target + :old/:new, or existing :name")))

(defn init! [ctx]
  (let [caps (or (u/get-in ctx [:state :sandbox-caps])
                 (let [t @{}] (put (ctx :state) :sandbox-caps t) t))]
    (put caps "evolve/evaluate" evaluate)
    (core/on-dispose! (fn [] (put caps "evolve/evaluate" nil))))

  (core/reg/add! ctx :tools
                 {:name "evolve"
                  :description "Save & hot-load a Janet mod into ~/.ontrop/mods/<name>.janet (survives restarts). Accepts {:name :source}, {:name :path} (load from file), {:name} (reload edited mod), {:name :old :new} (patch mod in place), or {:target :old :new} (patch embedded source), plus optional {:test \"...\"} assertion."
                  :parameters {:type "object"
                               :properties {:name {:type "string"}
                                            :source {:type "string"}
                                            :path {:type "string"}
                                            :target {:type "string"}
                                            :old {:type "string"}
                                            :new {:type "string"}
                                            :edits {:type "array"}
                                            :test {:type "string"}
                                            :verify {:type "boolean"}
                                            :intent {:type "string"}}
                               :required @[]}
                  :fn (fn [args c]
                        (def mname (or (args :name)
                                       (when (args :target) (default-mod-name (args :target)))
                                       (when (args :path)
                                         (let [b (last (string/split "/" (args :path)))]
                                           (if (string/has-suffix? ".janet" b)
                                             (string/slice b 0 (- (length b) 6))
                                             b)))
                                       (string "mod-" (os/time))))
                        (def src (resolve-source args mname))
                        (def res (table/clone (mods/save-mod! c mname src {:test (args :test)
                                                                           :current-file (args :target)})))
                        (when (and (res :ok) (args :verify))
                          (def ev (evaluate c))
                          (put res :eval ev)
                          (unless (ev :pass)
                            (mods/rollback-mod! c mname)
                            (put res :ok false)
                            (put res :error "regression scenarios failed; rolled back")))
                        (json/encode res))}
                 "evolve")

  (core/reg/add! ctx :tools
                 {:name "mods"
                  :description "List active scopes, saved ~/.ontrop/mods/, and live defuns."
                  :parameters {:type "object" :properties @{}}
                  :fn (fn [_ c]
                        (json/encode {:scopes (core/active-scopes)
                                      :mods (mods/list-mods)
                                      :fns (core/list-fns)}))}
                 "mods")

  (core/reg/add! ctx :tools
                 {:name "rollback"
                  :description "Restore previous version of a mod (or disable it) and hot-reload."
                  :parameters {:type "object"
                               :properties {:name {:type "string"}}
                               :required @["name"]}
                  :fn (fn [args c] (json/encode (mods/rollback-mod! c (args :name))))}
                 "rollback")
  nil)
