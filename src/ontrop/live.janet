# live.janet -- the Live Listener: `,expr` evaluates Janet directly in the
# running harness, bypassing the model entirely. This is the Lisp-native part
# of ontrop: inspect plugins, call tools, marshal a snapshot, walk the session
# tree -- whatever the runtime can do, the prompt can do.

(import ./harness :as h)
(import ./util :as u)
(import ./json :as json)
(import ./session :as session)
(import ./snapshot :as snap)
(import ./evolve :as evolve)
(import ./effects :as effects)
(import ./theme :as theme)
(import ./sources :as sources)

(def prefixes @["h/" "u/" "json/" "session/" "snap/" "evolve/" "effects/" "theme/"])

(defn- prefixed? [sym]
  (def s (string sym))
  (some |(string/has-prefix? $ s) prefixes))

(defn- note-tool! [ctx name args result]
  (def content
    (cond
      (table? result) (string (or (result :content) ""))
      (struct? result) (string (or (result :content) (string/format "%j" result)))
      (nil? result) ""
      (string result)))
  (def clipped (u/truncate (string/replace-all "\n" " " content) 2000))
  (when (not (empty? clipped))
    (session/append! (ctx :session) :user
                     {:content (string "[tool] " name " "
                                       (u/one-line (string/format "%j" (or args @{})) 120)
                                       "\n" clipped)
                      :tool true})))

(defn- tool-bindings [ctx]
  (def out @[])
  (each name (h/tool-names ctx)
    (when (and (not= "eval" name) (not= "source" name))
      (def t (h/tool ctx name))
      (when t
        (array/push out
                    [(symbol name)
                     (fn [args]
                       (def a (if (or (table? args) (struct? args)) args @{}))
                       (def r ((t :fn) a ctx))
                       (note-tool! ctx name a r)
                       r)]))))
  (array/push out
              ['tool
               (fn [name &opt args]
                 (def t (h/tool ctx (string name)))
                 (unless t (error (string "no such tool: " name)))
                 (def r ((t :fn) (or args @{}) ctx))
                 (note-tool! ctx (string name) args r)
                 r)])
  out)

(defn env-for [ctx]
  (def base (table/setproto @{} nil))
  (def cur (curenv))
  (eachp [sym v] cur
    (when (prefixed? sym) (put base sym v)))
  (each [name value] [['ctx ctx]
                      ['plugins (ctx :plugins)]
                      ['state (ctx :state)]
                      ['config (ctx :config)]
                      ['session (ctx :session)]
                      ['cwd (os/cwd)]
                      ['describe h/describe]]
    (put base name @{:value value}))
  # Imported modules are lexical aliases at compile time; a compiled image
  # does not keep `h/describe` style symbols in curenv. Bind the useful public
  # members explicitly so the live listener works in the release binary too.
  (each [name value]
    [['h/describe h/describe] ['h/tool-names h/tool-names] ['h/tool h/tool]
     ['h/plugin-list h/plugin-list]
     ['h/service h/service] ['h/state-get h/state-get] ['h/state-set h/state-set]
     ['h/handled? h/handled?] ['h/dispatch h/dispatch] ['h/command h/command]
     ['h/commands h/commands] ['h/loaded? h/loaded?]
     ['u/get-in u/get-in] ['u/one-line u/one-line] ['u/truncate u/truncate]
     ['u/uid u/uid] ['u/home u/home] ['u/sh-quote u/sh-quote]
     ['u/ensure-dir u/ensure-dir] ['u/read-file u/read-file]
     ['u/write-file u/write-file] ['u/ago u/ago] ['u/keywordize u/keywordize]
     ['json/encode json/encode] ['json/decode json/decode] ['json/get-in json/get-in]
     ['session/messages session/messages] ['session/tree session/tree]
     ['session/usage-totals session/usage-totals] ['session/tool-calls session/tool-calls]
     ['session/list-sessions session/list-sessions] ['session/latest-session session/latest-session]
     ['session/load-session session/load-session] ['session/fork session/fork]
     ['session/rewind session/rewind]
     ['snap/take snap/take] ['snap/load snap/load] ['snap/resume snap/resume]
     ['snap/list-snapshots snap/list-snapshots] ['snap/describe snap/describe]
     ['evolve/evaluate evolve/evaluate] ['evolve/admit evolve/admit]
     ['evolve/evolve! evolve/evolve!] ['evolve/lineage-list evolve/lineage-list]
     ['evolve/lineage-entry evolve/lineage-entry] ['evolve/rollback! evolve/rollback!]
     ['effects/run-fiber effects/run-fiber] ['effects/emit effects/emit]
     ['theme/dim theme/dim] ['theme/accent theme/accent] ['theme/bold theme/bold]
     ['theme/green theme/green] ['theme/red theme/red] ['theme/amber theme/amber]
     ['theme/cyan theme/cyan] ['theme/purple theme/purple]]
    (put base name @{:value value}))
  (def source-fn
    (fn [&opt x]
      (cond
        (nil? x) (((h/tool ctx "source") :fn) @{} ctx)
        (string? x) (sources/read x)
        (or (table? x) (struct? x)) (((h/tool ctx "source") :fn) x ctx)
        :else (sources/find (string x)))))
  (put base 'source @{:value source-fn})
  (put base 'sources @{:value (fn [] (sources/list-files))})
  (put base 'find-source @{:value (fn [x &opt n] (sources/find (string x) n))})
  (each [sym f] (tool-bindings ctx)
    (put base sym @{:value f}))
  base)

(defn- describe-value [v]
  (if (string? v)
    v
    (do
      (def r (protect (string/format "%j" v)))
      (if (r 0) (r 1) (string (type v))))))

(defn eval-code
  "Evaluate `code` in a child env with h/u/json/session/snap/... available.
  Returns {:ok bool :value string :error string}."
  [ctx code]
  (def parsed (protect (parse (string "(do\n" code "\n)"))))
  (if (not (parsed 0))
    {:ok false :error (string "parse error: " (parsed 1))}
    (do
      (def env (table/setproto (env-for ctx) (curenv)))
      (def compiled (protect (compile (parsed 1) env)))
      (if (not (and (compiled 0) (function? (compiled 1))))
        {:ok false :error (string "compile error: "
                                  (let [e (if (compiled 0) (compiled 1) (compiled 1))]
                                    (if (and (table? e) (e :error))
                                      (string (e :error) " (line " (e :line) ")")
                                      e)))}
        (do
          (def r (protect ((compiled 1))))
          (if (r 0)
            {:ok true :value (describe-value (r 1))}
            {:ok false :error (string (r 1))}))))))

(defn render [res]
  (if (res :ok)
    (string (theme/dim "=> ") (res :value))
    (theme/red (string "! " (res :error)))))
