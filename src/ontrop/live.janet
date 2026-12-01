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

(def prefixes @["h/" "u/" "json/" "session/" "snap/" "evolve/" "effects/" "theme/"])

(defn- prefixed? [sym]
  (def s (string sym))
  (some |(string/has-prefix? $ s) prefixes))

(defn- tool-bindings [ctx]
  (def out @[])
  (each name (h/tool-names ctx)
    (when (not= "eval" name)
      (def t (h/tool ctx name))
      (when t
        (array/push out [(symbol name)
                         (fn [args]
                           (def a (if (or (table? args) (struct? args)) args @{}))
                           ((t :fn) a ctx))]))))
  (array/push out ['tool
                   (fn [name &opt args]
                     (def t (h/tool ctx (string name)))
                     (unless t (error (string "no such tool: " name)))
                     ((t :fn) (or args @{}) ctx))])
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
  (each [sym f] (tool-bindings ctx)
    (put base sym @{:value f}))
  base)

(defn- describe-value [v]
  (def r (protect (string/format "%j" v)))
  (if (r 0) (r 1) (string (type v))))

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
