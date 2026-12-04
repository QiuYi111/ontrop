
(import ./util :as u)

(def scopes @{})

(defn on-dispose!
  "Attach a cleanup thunk `f` to the current (dyn :ontrop/scope), if any."
  [f]
  (when-let [s (dyn :ontrop/scope)]
    (def arr (or (get scopes s)
                 (let [a @[]] (put scopes s a) a)))
    (array/push arr f))
  f)

(defn dispose!
  "Run all cleanup thunks registered under `scope-name` in LIFO order."
  [scope-name]
  (when-let [arr (get scopes scope-name)]
    (var i (dec (length arr)))
    (while (>= i 0)
      (protect ((arr i)))
      (-- i))
    (put scopes scope-name nil)
    true))

(defn active-scopes []
  (sort (keys scopes)))

(defmacro scope
  "Evaluate `body` under `(dyn :ontrop/scope) = name`. If body throws, disposes `name`."
  [name & body]
  (with-syms [$s $r]
    ~(let [,$s ,name]
       (with-dyns [:ontrop/scope ,$s]
         (def ,$r (protect (do ,;body)))
         (unless (,$r 0)
           (,dispose! ,$s)
           (error (,$r 1)))
         (,$r 1)))))

(defn- remove-by-id! [arr id]
  (var i 0)
  (while (< i (length arr))
    (if (= ((arr i) :id) id)
      (array/remove arr i 1)
      (++ i)))
  arr)

(def fns @{})

(def live-fn-set! ontrop/live-fn-set!)
(def live-fn-intern ontrop/live-fn-intern)
(def live-fn-get ontrop/live-fn-get)
(def set-fn-name! ontrop/set-fn-name!)
(def live-fn-sym ontrop/live-fn-sym)

(defn ensure-fn-entry
  "Return the registry entry for `sym`, creating it if needed."
  [sym]
  (or (get fns sym)
      (let [e @{:base @[] :advices @[] :impl nil :cell nil}]
        (put fns sym e)
        e)))

(defn- collect-advices
  "Compose the active implementation of `entry` with its advice chain, outermost last."
  [entry]
  (def base (entry :base))
  (var cur (when (not (empty? base)) ((last base) :fn)))
  (when cur
    (each adv (entry :advices)
      (let [prev cur
            wrap (adv :fn)]
        (set cur (fn [& args] (apply wrap prev args))))))
  cur)

(defn- entry-empty? [entry]
  (and (empty? (entry :base)) (empty? (entry :advices))))

(defn- drop-if-empty!
  "Forget `sym` once its last base and advice are gone. The cell is unbound in
  C (`nil`), so any surviving call site panics with `undefined defun: sym`
  instead of silently running a stale closure, and `list-fns` stops listing it.
  The C-side registry still interns the same cell per symbol, so a later
  `defun` of `sym` revives existing call sites without a new lookup."
  [sym entry]
  (when (and (entry-empty? entry) (= entry (get fns sym)))
    (def cell (get entry :cell))
    (when cell
      (put entry :impl nil)
      (live-fn-set! cell nil))
    (put fns sym nil)))

(defn- rebuild-fn!
  "Recompute the active implementation of `entry` and publish it into its
  LiveFn cell. Existing references to the cell, including ones captured by a
  closure or restored from a snapshot, immediately see the new implementation."
  [entry]
  (def impl (collect-advices entry))
  (put entry :impl impl)
  (def cell (get entry :cell))
  (if cell
    (live-fn-set! cell impl))
  impl)

(defn- rebuild-or-drop!
  "Rebuild `entry`, or drop the symbol when nothing is left to dispatch to."
  [sym entry]
  (if (entry-empty? entry)
    (drop-if-empty! sym entry)
    (rebuild-fn! entry)))

(defn reserve-fn!
  "Return the process-wide LiveFn cell for `sym`, creating it if needed.
  The cell is a C-level value: calling it dispatches to its current
  implementation with native argument passing, `yield` and tail calls."
  [sym &opt arity]
  (def entry (ensure-fn-entry sym))
  (unless (entry :cell)
    (put entry :cell (live-fn-intern sym)))
  (entry :cell))

(defn bind-fn!
  "Publish `f` as the active implementation of `sym` (token-tracked)."
  [sym f &opt arity]
  (def entry (ensure-fn-entry sym))
  (unless (entry :cell)
    (put entry :cell (live-fn-intern sym)))
  (def id (u/uid "fn_"))
  (array/push (entry :base) @{:id id :fn f})
  (rebuild-fn! entry)
  (on-dispose! (fn []
                 (remove-by-id! (entry :base) id)
                 (rebuild-or-drop! sym entry)))
  (entry :cell))

(each [sym v]
  [['ontrop-reserve-fn! reserve-fn!]
   ['ontrop-bind-fn! bind-fn!]
   ['ontrop-set-fn-name! set-fn-name!]]
  (put root-env sym @{:value v}))

(defn call
  "Invoke the current active implementation of late-bound `sym`."
  [sym args]
  (def entry (get fns sym))
  (def cell (and entry (entry :cell)))
  (unless cell (error (string "undefined defun: " sym)))
  (apply cell args))

(defn rehydrate-live-fns!
  "Republish every registered implementation into its process-wide cell.

  A restored image carries the `impl` functions but not the C-side registry
  binding, so each cell must be given its implementation again before any
  registered function runs. Call once, after the image is unmarshalled."
  []
  (var n 0)
  (eachp [sym entry] fns
    (when entry
      (def cell (live-fn-intern sym))
      (put entry :cell cell)
      (when-let [impl (entry :impl)]
        (live-fn-set! cell impl)
        (++ n))))
  n)

(defn advice!
  "Wrap late-bound `sym` with `(fn [orig & args] ...)` (token-tracked for dispose!).
  Fails loudly when `sym` has no registered implementation: a silent empty entry
  would make the caller believe the wrapper is active when it never runs."
  [sym wrapper]
  (def entry (get fns sym))
  (unless entry
    (error (string "advice!: " sym " is not a live defun"
                   " (not defined with `defn`, or defined in the bootstrap kernel);"
                   " nothing was registered")))
  (unless (entry :impl)
    (error (string "advice!: " sym " has no active implementation yet")))
  (def id (u/uid "adv_"))
  (array/push (entry :advices) @{:id id :fn wrapper})
  (rebuild-fn! entry)
  (on-dispose! (fn []
                 (remove-by-id! (entry :advices) id)
                 (rebuild-or-drop! sym entry)))
  id)

(defn revert!
  "Pop the top advice (or top override if >1 base) for `sym`."
  [sym]
  (def entry (get fns sym))
  (unless entry (error (string "revert!: " sym " is not a live defun")))
  (cond
    (not (empty? (entry :advices))) (array/pop (entry :advices))
    (> (length (entry :base)) 1) (array/pop (entry :base))
    (error (string "cannot revert base definition of " sym)))
  (rebuild-or-drop! sym entry)
  {:sym sym :bases (length (entry :base)) :advices (length (entry :advices))})

(defn list-fns []
  (sort (keep |(when (get fns $) $) (keys fns))))

(defn fn-bindings
  "Return a table mapping every active `defun` symbol to its late-bound dispatcher."
  []
  (def out @{})
  (eachp [sym entry] fns
    (when (and entry (entry :cell))
      (put out sym (entry :cell))))
  out)

(defn parse-fn-head
  "Split `(defn name & more)` into its pieces, mirroring Janet's own `defn`:
  leading docstring and keyword modifiers are collected, the first tuple is the
  parameter list, and everything from there on is the function tail."
  [name more]
  (def n (length more))
  (def modifiers @[])
  (var docstr nil)
  (var i 0)
  (var args nil)
  (var body-from nil)
  (while (< i n)
    (def x (in more i))
    (cond
      (string? x) (do (set docstr x) (++ i))
      (keyword? x) (do (array/push modifiers x) (++ i))
      (indexed? x) (do (set args x) (set body-from (inc i)) (set i n))
      (error (string "defn " name ": expected a parameter list, got "
                     (type x)))))
  (unless args (error (string "defn " name ": missing parameter list")))
  {:docstr docstr
   :modifiers modifiers
   :args args
   :tail (tuple/slice more (or body-from n))})

(defn defn-form
  "Expand `(defn name [args] body...)` into a live definition.
  Two-stage: `reserve-fn!` binds `name` to a LiveFn cell with a plain immutable
  `def`, then `bind-fn!` publishes the implementation. Because `name` already
  resolves to the cell while the body is compiled, self-recursion goes through
  the cell, and the module export stays a native `:value` binding so reflection
  and fiber marshalling keep working.

  The implementation keeps the original parameter list verbatim: the VM hands
  arguments straight to it, so `&opt`, `&named`, `& rest`, destructuring and
  arity errors are exactly native. The anonymous `fn` is given the real name so
  tracebacks stay clean.

  `ns` prefixes unqualified names. `opts :live` false emits a native `defn`
  (used for private definitions and for the bootstrap kernel)."
  [name more ns opts]
  (def opts (or opts @{}))
  (def head (parse-fn-head name more))
  (def sname (string name))
  (def canon (if (and ns (not (string/find "/" sname)))
               (symbol ns "/" sname)
               name))
  (if (opts :live)
    (let [docstr (head :docstr)
          sig (string "(" sname
                      (string/join (map |(string/format " %j" $) (head :args)) "")
                      ")")
          doctext (string sig "\n\n" (or docstr ""))]
      ~(upscope
         (def ,name ,;(head :modifiers) ,doctext (ontrop-reserve-fn! ',canon))
         (ontrop-bind-fn! ',canon
                    (ontrop-set-fn-name! (fn ,(head :args) ,;(head :tail)) ,(string canon)))))
    (let [parts @[]
          _ (when-let [d (head :docstr)] (array/push parts d))
          _ (each m (head :modifiers) (array/push parts m))
          _ (array/push parts (head :args))
          _ (each x (head :tail) (array/push parts x))]
      (tuple 'defn name ;parts))))

(defmacro defun
  "Define a late-bound, scope-tracked, advice-able function.
  Uses `(dyn :ontrop/ns)` as namespace prefix when `name` has no `/`."
  [name & more]
  (defn-form name more (dyn :ontrop/ns) {:live true}))

(defn live-form
  "Rewrite a top-level definition form into its live equivalent.
  `defn` becomes late-bound and advice-able; `defn-` stays a native private
  function. Every other form is returned unchanged, and only top-level forms are
  passed through here, so a `defn` nested in a function body keeps native
  semantics (a nested live definition would re-register on every call).

  `opts` may carry `:ns` (namespace prefix; falls back to `:ontrop/ns`) and
  `:live` false to leave a module entirely native."
  [form opts]
  (def opts (or opts @{}))
  (if (and (has-key? opts :live) (not (opts :live)))
    form
    (if (and (tuple? form) (some |(= (first form) $) ['defn 'defn- 'core/defun]))
      (defn-form (get form 1)
                 (tuple/slice form 2)
                 (or (opts :ns) (dyn :ontrop/ns))
                 {:live (not= (first form) 'defn-)})
      form)))

(defn ns-for
  "Derive a namespace prefix from a module path: `mods/repl/editor.janet` -> `editor`."
  [path]
  (def base (last (string/split "/" (string path))))
  (if (string/has-suffix? ".janet" base)
    (string/slice base 0 (- (length base) 6))
    (if (string/has-suffix? ".jimage" base)
      (string/slice base 0 (- (length base) 7))
      base)))

(defn make-ctx []
  @{:id (u/uid "c_")
    :config @{}
    :session nil
    :state @{}
    :handlers @{}
    :registries @{}})

(defn clone-ctx
  "Clone `ctx` for isolated trial evaluation."
  [ctx]
  (def copy @{:id (u/uid "c_")
              :config (table/clone (or (ctx :config) @{}))
              :session (ctx :session)
              :state (table/clone (or (ctx :state) @{}))
              :handlers @{}
              :registries @{}})
  (eachp [k v] (or (ctx :handlers) @{})
    (put (copy :handlers) k (array/slice v)))
  (eachp [k v] (or (ctx :registries) @{})
    (put (copy :registries) k (array/slice v)))
  copy)

(defn handle
  "Register a terminal handler for `tag`: (fn [payload next ctx])."
  [ctx tag f]
  (def id (u/uid "eff_"))
  (def hs (or (get (ctx :handlers) tag)
              (let [a @[]] (put (ctx :handlers) tag a) a)))
  (array/push hs @{:id id :fn f})
  (on-dispose! (fn []
                 (when-let [cur (get (ctx :handlers) tag)]
                   (remove-by-id! cur id))))
  f)

(defn intercept
  "Register an outermost interceptor for `tag`."
  [ctx tag f]
  (def id (u/uid "eff_"))
  (def hs (or (get (ctx :handlers) tag)
              (let [a @[]] (put (ctx :handlers) tag a) a)))
  (array/insert hs 0 @{:id id :fn f})
  (on-dispose! (fn []
                 (when-let [cur (get (ctx :handlers) tag)]
                   (remove-by-id! cur id))))
  f)

(defn handled? [ctx tag]
  (def hs (get (ctx :handlers) tag))
  (and hs (not (empty? hs))))

(defn dispatch [ctx tag payload]
  (def handlers (get (ctx :handlers) tag))
  (unless (and handlers (not (empty? handlers)))
    (error (string "unhandled effect " tag)))
  (defn- step [i p]
    (if (>= i (length handlers))
      (error (string "effect " tag " reached the end of its chain without a result"))
      (((handlers i) :fn) p (fn [p2] (step (inc i) p2)) ctx)))
  (step 0 payload))

(defn reg/add!
  "Register `item` in `reg-name` (optionally keyed by `key`). Token-tracked."
  [ctx reg-name item &opt key]
  (def id (u/uid "reg_"))
  (def arr (or (get (ctx :registries) reg-name)
               (let [a @[]] (put (ctx :registries) reg-name a) a)))
  (array/push arr @{:id id :key key :value item})
  (on-dispose! (fn []
                 (when-let [cur (get (ctx :registries) reg-name)]
                   (remove-by-id! cur id))))
  item)

(defn reg/get [ctx reg-name key]
  (var found nil)
  (each e (or (get (ctx :registries) reg-name) @[])
    (when (= (e :key) key) (set found (e :value))))
  found)

(defn reg/list [ctx reg-name]
  (def arr (or (get (ctx :registries) reg-name) @[]))
  (def by-key @{})
  (def unkeyed @[])
  (each e arr
    (if (nil? (e :key))
      (array/push unkeyed (e :value))
      (put by-key (e :key) (e :value))))
  (def seen @{})
  (def out @[])
  (each e arr
    (def k (e :key))
    (when (and (not (nil? k)) (not (get seen k)))
      (put seen k true)
      (array/push out (get by-key k))))
  (array/concat out unkeyed))

(defn reg/keys [ctx reg-name]
  (def arr (or (get (ctx :registries) reg-name) @[]))
  (def seen @{})
  (def out @[])
  (each e arr
    (def k (e :key))
    (when (and (not (nil? k)) (not (get seen k)))
      (put seen k true)
      (array/push out k)))
  (sort out))

(defn describe [ctx]
  {:id (ctx :id)
   :scopes (active-scopes)
   :fns (length (list-fns))
   :effects (sort (keys (ctx :handlers)))
   :registries (tabseq [[k v] :pairs (ctx :registries)] k (length v))})
