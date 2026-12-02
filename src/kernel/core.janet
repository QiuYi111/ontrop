# kernel/core.janet -- 4-primitive live Janet kernel:
#   1. Dynamic scope / dispose! (non-LIFO token cleanup)
#   2. Late-bound token-stacked defun / advice! / revert!
#   3. Effect chains (handle / intercept / dispatch)
#   4. Generic token-tracked registries (reg/add! / reg/get / reg/list / reg/keys)

(import ./util :as u)

# ---------------------------------------------------------------------------
# 1. Dynamic scope & non-LIFO cleanup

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

# ---------------------------------------------------------------------------
# 2. Late-bound token-stacked defun / advice! / revert!

(def fns @{})

(defn- rebuild-fn! [entry]
  (def base (entry :base))
  (var cur (when (not (empty? base)) ((last base) :fn)))
  (when cur
    (each adv (entry :advices)
      (let [prev cur
            wrap (adv :fn)]
        (set cur (fn [& args] (wrap prev ;args))))))
  (put entry :fn cur)
  cur)

(defn call
  "Invoke the current active implementation of late-bound `sym`."
  [sym args]
  (def entry (get fns sym))
  (def f (and entry (entry :fn)))
  (unless f (error (string "undefined defun: " sym)))
  (apply f args))

(defn- ensure-fn-entry [sym]
  (or (get fns sym)
      (let [e @{:base @[] :advices @[] :fn nil :dispatch nil}]
        (put e :dispatch (fn [& args] (call sym args)))
        (put fns sym e)
        e)))

(defn register-fn!
  "Push `f` as the active implementation of `sym` (token-tracked for dispose!).
  Returns the stable late-bound dispatcher function."
  [sym f]
  (def entry (ensure-fn-entry sym))
  (def id (u/uid "fn_"))
  (array/push (entry :base) @{:id id :fn f})
  (rebuild-fn! entry)
  (on-dispose! (fn []
                 (remove-by-id! (entry :base) id)
                 (rebuild-fn! entry)))
  (entry :dispatch))

(defn advice!
  "Wrap late-bound `sym` with `(fn [orig & args] ...)` (token-tracked for dispose!)."
  [sym wrapper]
  (def entry (ensure-fn-entry sym))
  (def id (u/uid "adv_"))
  (array/push (entry :advices) @{:id id :fn wrapper})
  (rebuild-fn! entry)
  (on-dispose! (fn []
                 (remove-by-id! (entry :advices) id)
                 (rebuild-fn! entry)))
  id)

(defn revert!
  "Pop the top advice (or top override if >1 base) for `sym`."
  [sym]
  (def entry (get fns sym))
  (unless entry (error (string "unknown defun: " sym)))
  (cond
    (not (empty? (entry :advices))) (array/pop (entry :advices))
    (> (length (entry :base)) 1) (array/pop (entry :base))
    (error (string "cannot revert base definition of " sym)))
  (rebuild-fn! entry)
  {:sym sym :bases (length (entry :base)) :advices (length (entry :advices))})

(defn list-fns []
  (sort (keys fns)))

(defn fn-bindings
  "Return a table mapping every active `defun` symbol to its late-bound dispatcher."
  []
  (def out @{})
  (eachp [sym entry] fns
    (when (entry :fn)
      (put out sym (entry :dispatch))))
  out)

(defmacro defun
  "Define a late-bound, scope-tracked, advice-able function.
  Uses `(dyn :ontrop/ns)` as namespace prefix when `name` has no `/`."
  [name & more]
  (def has-doc (string? (first more)))
  (def docstr (if has-doc (first more) nil))
  (def rest-forms (if has-doc (slice more 1) more))
  (def args (first rest-forms))
  (def body (slice rest-forms 1))
  (def sname (string name))
  (def ns (dyn :ontrop/ns))
  (def canon (if (and ns (not (string/find "/" sname)))
               (symbol ns "/" sname)
               name))
  (if docstr
    ~(def ,name ,docstr (,register-fn! ',canon (fn ,name ,args ,;body)))
    ~(def ,name (,register-fn! ',canon (fn ,name ,args ,;body)))))

# ---------------------------------------------------------------------------
# 3. Context & effect chains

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
  (defn step [i p]
    (if (>= i (length handlers))
      (error (string "effect " tag " reached the end of its chain without a result"))
      (((handlers i) :fn) p (fn [p2] (step (inc i) p2)) ctx)))
  (step 0 payload))

# ---------------------------------------------------------------------------
# 4. Generic token-tracked registries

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
   :fns (length fns)
   :effects (sort (keys (ctx :handlers)))
   :registries (tabseq [[k v] :pairs (ctx :registries)] k (length v))})
