
(import ./core :as core)
(import ./effects :as effects)
(import ./sources :as sources)
(import ./paths :as paths)
(import ./json :as json)
(import ./util :as u)

(defn- write-out [buf sep args]
  (for i 0 (length args)
    (when (and sep (> i 0)) (buffer/push-string buf sep))
    (buffer/push-string buf (u/safe-str (args i))))
  (buffer/push-byte buf 0x0a)
  nil)

(defn- add-tool! [ctx t]
  (def name (string (t :name)))
  (unless (t :fn) (error (string "tool " name " has no :fn")))
  (core/reg/add! ctx :tools t name))

(defn- add-command! [ctx cmd]
  (def name (cmd :name))
  (unless name (error "command has no :name"))
  (unless (cmd :run) (error (string "command " name " has no :run")))
  (core/reg/add! ctx :commands (merge cmd {:name name}) name)
  (each a (or (cmd :aliases) @[])
    (core/reg/add! ctx :commands (merge cmd {:name name :alias-of name}) a))
  cmd)

(defn- add-section! [ctx name f &opt order]
  (core/reg/add! ctx :prompt/sections {:name name :fn f :order (or order 50)} name))

(defn- add-key! [ctx key f &opt name]
  (core/reg/add! ctx :repl/keys {:key key :fn f :name name} (or name key)))

(defn- add-segment! [ctx name f &opt order]
  (core/reg/add! ctx :repl/prompt-segments {:name name :fn f :order (or order 50)} name))

(defn- add-completer! [ctx name f &opt order]
  (core/reg/add! ctx :repl/completers {:name name :fn f :order (or order 50)} name))

(defn- add-model! [ctx name match-fn spec &opt priority]
  (core/reg/add! ctx :models/specs {:name name :match match-fn :spec spec :priority (or priority 50)} name))

(defn- add-subcommand! [ctx name f &opt summary]
  (core/reg/add! ctx :cli/subcommands {:name name :run f :summary (or summary "")} name))

(defn- add-skill! [ctx spec]
  (core/reg/add! ctx :skills spec (string (spec :name))))

(defn make-live-env
  "Build a full Janet environment enriched with Emacs/Scope & kernel APIs."
  [&opt opts]
  (def opts (or opts @{}))
  (def env (make-env))

  (each [sym val]
    [['core/scope (get core/scope :value)]
     ['core/defun (get core/defun :value)]
     ['core/dispose! core/dispose!]
     ['core/on-dispose! core/on-dispose!]
     ['core/active-scopes core/active-scopes]
     ['core/advice! core/advice!]
     ['core/revert! core/revert!]
     ['core/list-fns core/list-fns]
     ['core/fn-bindings core/fn-bindings]
     ['core/rehydrate-live-fns! core/rehydrate-live-fns!]
     ['core/reserve-fn! core/reserve-fn!]
     ['core/bind-fn! core/bind-fn!]
     ['ontrop-reserve-fn! core/reserve-fn!]
     ['ontrop-bind-fn! core/bind-fn!]
     ['ontrop-set-fn-name! core/set-fn-name!]
     ['ontrop/live-fn-intern core/live-fn-intern]
     ['ontrop/live-fn-set! core/live-fn-set!]
     ['ontrop/live-fn-get core/live-fn-get]
     ['ontrop/set-fn-name! core/set-fn-name!]
     ['ontrop/live-fn-sym core/live-fn-sym]
     ['core/make-ctx core/make-ctx]
     ['core/clone-ctx core/clone-ctx]
     ['core/handle core/handle]
     ['core/intercept core/intercept]
     ['core/handled? core/handled?]
     ['core/dispatch core/dispatch]
     ['core/reg/add! core/reg/add!]
     ['core/reg/get core/reg/get]
     ['core/reg/list core/reg/list]
     ['core/reg/keys core/reg/keys]
     ['core/describe core/describe]
     ['effects/emit effects/emit]
     ['effects/run-fiber effects/run-fiber]
     ['effects/spawn effects/spawn]
     ['sources/list-files sources/list-files]
     ['sources/list-assets sources/list-assets]
     ['sources/read sources/read]
     ['sources/find sources/find]
     ['paths/config-home paths/config-home]
     ['paths/data-home paths/data-home]
     ['paths/config-file paths/config-file]
     ['paths/mods-dir paths/mods-dir]
     ['paths/init-file paths/init-file]
     ['paths/sessions paths/sessions]
     ['paths/snapshots paths/snapshots]
     ['paths/history paths/history]
     ['json/encode json/encode]
     ['json/decode json/decode]
     ['json/decode-prefix json/decode-prefix]
     ['json/get-in json/get-in]
     ['json/null json/null]
     ['u/get-in u/get-in] ['u/one-line u/one-line] ['u/truncate u/truncate]
     ['u/uid u/uid] ['u/home u/home] ['u/expand-home u/expand-home]
     ['u/sh-quote u/sh-quote] ['u/ensure-dir u/ensure-dir]
     ['u/read-file u/read-file] ['u/write-file u/write-file]
     ['u/append-file u/append-file] ['u/ago u/ago] ['u/lines u/lines]
     ['u/keywordize u/keywordize] ['u/content-hash u/content-hash]
     ['u/token-estimate u/token-estimate] ['u/iso-time u/iso-time]
     ['u/format-bytes u/format-bytes] ['u/file-size u/file-size]

     ['dispose! core/dispose!]
     ['on-dispose! core/on-dispose!]
     ['advice! core/advice!]
     ['revert! core/revert!]
     ['handle core/handle]
     ['intercept core/intercept]
     ['dispatch core/dispatch]
     ['handled? core/handled?]
     ['reg/add! core/reg/add!]
     ['reg/get core/reg/get]
     ['reg/list core/reg/list]
     ['reg/keys core/reg/keys]
     ['describe core/describe]
     ['emit effects/emit]
     ['clone-ctx core/clone-ctx]
     ['add-tool! add-tool!]
     ['add-command! add-command!]
     ['add-section! add-section!]
     ['add-key! add-key!]
     ['add-segment! add-segment!]
     ['add-completer! add-completer!]
     ['add-model! add-model!]
     ['add-subcommand! add-subcommand!]
     ['add-skill! add-skill!]
     ['tool (fn [ctx name] (core/reg/get ctx :tools (string name)))]
     ['tool-names (fn [ctx] (core/reg/keys ctx :tools))]
     ['get-in u/get-in] ['truncate u/truncate] ['content-hash u/content-hash]
     ['string/lower string/ascii-lower] ['string/upper string/ascii-upper]
     ['source sources/read] ['sources sources/list-files] ['find-source sources/find]]
    (put env sym @{:value val}))

  (put env 'defun @{:macro true :value core/defun})
  (put env 'scope @{:macro true :value core/scope})
  (put env 'core/defun @{:macro true :value core/defun})
  (put env 'core/scope @{:macro true :value core/scope})

  (eachp [sym val] (core/fn-bindings)
    (put env sym @{:value val}))

  (when-let [buf (opts :capture-out)]
    (put env 'print @{:value (fn [& xs] (write-out buf nil xs))})
    (put env 'println @{:value (fn [& xs] (write-out buf " " xs))})
    (put env 'prin @{:value (fn [& xs]
                              (each x xs (buffer/push-string buf (u/safe-str x)))
                              nil)})
    (put env 'printf @{:value (fn [fmt & xs]
                                (buffer/push-string buf (string/format fmt ;xs))
                                (buffer/push-byte buf 0x0a)
                                nil)})
    (put env 'eprint @{:value (fn [& xs] (write-out buf nil xs))})
    (put env 'eprin @{:value (fn [& xs]
                               (each x xs (buffer/push-string buf (u/safe-str x)))
                               nil)})
    (put env 'eprintf @{:value (fn [fmt & xs]
                                 (buffer/push-string buf (string/format fmt ;xs))
                                 (buffer/push-byte buf 0x0a)
                                 nil)})
    (put env 'pp @{:value (fn [x]
                            (buffer/push-string buf (string/format "%j\n" x))
                            x)}))

  (when (opts :block-exit)
    (put env 'os/exit @{:value (fn [& _]
                                 (error "os/exit is disabled inside eval; return a value instead"))}))

  (when-let [extra (opts :extra)]
    (eachp [k v] extra
      (put env (if (string? k) (symbol k) k) @{:value v})))
  env)

(defn eval-source
  "Compile and execute Janet source text in a live environment."
  [src &opt opts]
  (sources/install-module-loader!)
  (def parsed (protect (parse-all src)))
  (unless (parsed 0) (error (string "parse error: " (parsed 1))))
  (def e (make-live-env opts))
  (when-let [cf (and opts (opts :current-file))]
    (put e :current-file cf))
  (def lf-opts (if (and opts (or (opts :ns) (opts :current-file)))
                 (merge opts {:ns (or (opts :ns)
                                      (core/ns-for (opts :current-file))
                                      (dyn :ontrop/ns))})
                 opts))
  (when-let [cur-env (fiber/getenv (fiber/current))]
    (eachp [k v] cur-env
      (when (and (keyword? k) (not (has-key? e k)))
        (put e k v))))
  (with-dyns [:current-file (or (and opts (opts :current-file)) (dyn :current-file))
              :ontrop/ns (or (and opts (opts :ns)) (dyn :ontrop/ns))]
    (var last-val nil)
    (each form (parsed 1)
      (def compiled (protect (compile (core/live-form form lf-opts) e)))
      (unless (and (compiled 0) (function? (compiled 1)))
        (error (string "compile error: "
                       (let [err (compiled 1)]
                         (if (and (table? err) (err :error))
                           (string (err :error) " (line " (err :line) ")")
                           err)))))
      (def fib (fiber/new (compiled 1) :pi))
      (fiber/setenv fib e)
      (set last-val (resume fib))
      (when (= :error (fiber/status fib)) (error last-val)))
    last-val))
