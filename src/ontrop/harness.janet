# harness.janet -- the micro-Cordis.
#
# The whole agent is a table. Everything -- the loop, tools, the LLM client,
# compaction, the UI -- is a plugin that mutates that table. There is no
# privileged kernel: removing every plugin leaves an inert hash map.
#
# Reversibility
#   Every registration (effect handler, interceptor, tool, service) records a
#   removal thunk in a per-mount collector. Unmounting runs the collector in
#   LIFO order, exactly like a Cordis effect scope / Janet fiber unwind.
#
# Scoping
#   `clone-harness` produces a scoped child: it inherits services/config/state
#   through the table prototype, while plugins/handlers/tools are copied so a
#   candidate can be mounted, evaluated, and thrown away without touching the
#   live harness.

(import ./util :as u)

(defn make-harness [&opt parent]
  (def h @{:id (u/uid "h_")
           :plugins @{}          # name -> plugin record (with :cleanups)
           :order @[]            # mount order (LIFO unmount)
           :handlers @{}         # effect tag -> array of (fn [payload next ctx])
           :tools @{}            # name(string) -> {:name :description :parameters :fn}
           :services @{}         # name -> value provided by plugins
           :commands @{}         # name -> command record (reversible, like tools)
           :config @{}           # user config
           :state @{}            # mutable runtime flags (cancel, steer, stats)
           :meta @{:created (os/time)}})
  (when parent (table/setproto h parent))
  h)

(defn clone-harness
  "A scoped child harness: own copies of the mutable registries, inherited
  services/config/state via the prototype chain."
  [parent]
  (def h (make-harness parent))
  (put h :plugins (table/clone (parent :plugins)))
  (put h :order (array ;(parent :order)))
  (put h :handlers (table/clone (parent :handlers)))
  (eachp [tag hs] (parent :handlers)
    (put (h :handlers) tag (array ;hs)))
  (put h :tools (table/clone (parent :tools)))
  (put h :commands (table/clone (parent :commands)))
  h)

(defn- collector []
  (dyn :ontrop/collector))

(defn- on-cleanup! [f]
  (when-let [c (collector)] (array/push c f))
  f)

(defn- remove-by [arr pred]
  (var i 0)
  (while (< i (length arr))
    (if (pred (arr i))
      (array/remove arr i 1)
      (++ i)))
  arr)

# ---------------------------------------------------------------------------
# effects

(defn- unregister! [ctx tag f]
  (when-let [cur (get (ctx :handlers) tag)]
    (remove-by cur |(= $ f))))

(defn handle
  "Register a terminal handler for `tag`. Handlers are (fn [payload next ctx]).
  A terminal handler does not call `next`."
  [ctx tag f]
  (def hs (or (get (ctx :handlers) tag)
              (let [h @[]]
                (put (ctx :handlers) tag h)
                h)))
  (array/push hs f)
  (on-cleanup! (fn [] (unregister! ctx tag f))))

(defn intercept
  "Register an interceptor for `tag`. Interceptors wrap: `next` continues the
  chain. Newest interceptor is outermost (Cordis ordering)."
  [ctx tag f]
  (def hs (or (get (ctx :handlers) tag)
              (let [h @[]]
                (put (ctx :handlers) tag h)
                h)))
  (array/insert hs 0 f)
  (on-cleanup! (fn [] (unregister! ctx tag f))))

(defn handled? [ctx tag]
  (not (empty? (get (ctx :handlers) tag))))

(defn dispatch
  "Run the handler chain for an effect tag."
  [ctx tag payload]
  (def handlers (get (ctx :handlers) tag))
  (unless (and handlers (not (empty? handlers)))
    (error (string "unhandled effect " tag)))
  (defn step [i p]
    (if (>= i (length handlers))
      (error (string "effect " tag " reached the end of its chain without a result"))
      ((handlers i) p (fn [p2] (step (inc i) p2)) ctx)))
  (step 0 payload))

# ---------------------------------------------------------------------------
# tools

(defn add-tool [ctx t]
  (def name (string (t :name)))
  (unless (t :fn) (error (string "tool " name " has no :fn")))
  (def prev (get (ctx :tools) name))
  (put (ctx :tools) name t)
  (on-cleanup! (fn []
                 (if prev
                   (put (ctx :tools) name prev)
                   (put (ctx :tools) name nil))))
  t)

(defn tool [ctx name]
  (get (ctx :tools) (string name)))

(defn tool-names [ctx]
  (sort (keys (ctx :tools))))

(defn tool-specs
  "Tool descriptions in the shape both OpenAI and Anthropic accept."
  [ctx]
  (def out @[])
  (eachp [name t] (ctx :tools)
    (array/push out {:name name
                     :description (or (t :description) "")
                     :parameters (or (t :parameters) @{:type "object" :properties @{}})}))
  (sort-by |($ :name) out))

# ---------------------------------------------------------------------------
# commands

(defn register-command!
  "Register a slash command. Like a tool, it is an effect-scoped resource:
  unmounting the plugin that added it removes the command (and aliases)."
  [ctx cmd]
  (def name (cmd :name))
  (unless name (error "command has no :name"))
  (unless (cmd :run) (error (string "command " name " has no :run")))
  (def names @[name])
  (each a (or (cmd :aliases) @[]) (array/push names a))
  (def prev @{})
  (each n names
    (put prev n (get (ctx :commands) n))
    (put (ctx :commands) n (merge cmd {:name name :alias-of name})))
  (on-cleanup! (fn []
                 (each n names
                   (if-let [p (get prev n)]
                     (put (ctx :commands) n p)
                     (put (ctx :commands) n nil)))))
  cmd)

(defn command [ctx name]
  (get (ctx :commands) name))

(defn command-names [ctx]
  (sort (keys (ctx :commands))))

(defn commands [ctx]
  (def seen @{})
  (def out @[])
  (eachp [n c] (ctx :commands)
    (unless (get seen (c :name))
      (put seen (c :name) true)
      (array/push out c)))
  (sort-by |($ :name) out))

# ---------------------------------------------------------------------------
# services

(defn provide [ctx name value]
  (def prev (get (ctx :services) name))
  (put (ctx :services) name value)
  (on-cleanup! (fn []
                 (if (nil? prev)
                   (put (ctx :services) name nil)
                   (put (ctx :services) name prev))))
  value)

(defn service [ctx name &opt dflt]
  (get (ctx :services) name dflt))

# ---------------------------------------------------------------------------
# plugins

(defn plugin? [x]
  (and (table? x) (x :name) (x :setup)))

(defn loaded? [ctx name]
  (not (nil? (get (ctx :plugins) name))))

(defn- run-cleanups [cs]
  (each f (reverse cs)
    (def r (protect (f)))
    (when (not (r 0))
      (u/paint :yellow (string "  ! cleanup failed: " (r 1) "\n")))))

(defn mount
  "Mount a plugin table. Returns the plugin record.
  Plugin: {:name :version :deps :description :source :setup (fn [ctx] ...)}"
  [ctx p]
  (def name (p :name))
  (unless name (error "plugin has no :name"))
  (when (loaded? ctx name)
    (error (string "plugin " name " is already mounted")))
  (each dep (or (p :deps) @[])
    (unless (loaded? ctx dep)
      (error (string "plugin " name " requires " dep ", which is not mounted"))))
  (def cs @[])
  (def rec @{:name name
            :version (or (p :version) 1)
            :description (or (p :description) "")
            :deps (or (p :deps) @[])
            :source (p :source)
            :setup (p :setup)
            :hash (or (p :hash) (if (p :source) (u/content-hash (p :source)) nil))
            :mounted-at (os/time)
            :cleanups cs})
  (put (ctx :plugins) name rec)
  (array/push (ctx :order) name)
  (def r (protect (with-dyns [:ontrop/collector cs] ((p :setup) ctx))))
  (if (r 0)
    rec
    (do
      (run-cleanups cs)
      (put (ctx :plugins) name nil)
      (put ctx :order (filter |(not= $ name) (ctx :order)))
      (error (string "plugin " name " failed to mount: " (r 1))))))

(defn unmount [ctx name]
  (when-let [p (get (ctx :plugins) name)]
    (run-cleanups (p :cleanups))
    (put (ctx :plugins) name nil)
    (put ctx :order (filter |(not= $ name) (ctx :order)))
    true))

(defn unmount-all [ctx]
  (each name (reverse (array ;(ctx :order)))
    (unmount ctx name)))

(defn- move-order! [ctx name idx]
  (when (and idx (>= idx 0))
    (def order (ctx :order))
    (def cur (index-of order name))
    (when cur
      (array/remove order cur 1)
      (array/insert order (min idx (length order)) name))))

(defn remount
  "Hot-swap a plugin atomically: unmount the old definition, mount the new
  one, and put the old definition back if setup fails."
  [ctx p]
  (def name (p :name))
  (def old (get (ctx :plugins) name))
  (def idx (index-of (ctx :order) name))
  (when old (unmount ctx name))
  (def r (protect (mount ctx p)))
  (if (r 0)
    (do
      (move-order! ctx name idx)
      (r 1))
    (do
      (def restored
        (if old
          (protect (mount ctx old))
          [true nil]))
      (when (and old (restored 0))
        (move-order! ctx name idx))
      (error (string "remount of " name " failed: " (r 1)
                     (if (and old (not (restored 0)))
                       (string "; restoring the old plugin also failed: " (restored 1))
                       ""))))))

(defn plugin-list [ctx]
  (map (fn [n] (get (ctx :plugins) n)) (ctx :order)))

(defn describe [ctx]
  {:id (ctx :id)
   :plugins (map |{:name ($ :name) :version ($ :version) :hash ($ :hash)}
                 (plugin-list ctx))
   :tools (tool-names ctx)
   :effects (sort (keys (ctx :handlers)))})

# ---------------------------------------------------------------------------
# config

(defn config [ctx k &opt dflt]
  (get (ctx :config) k dflt))

(defn set-config [ctx k v]
  (put (ctx :config) k v) v)

(defn state-get [ctx k &opt dflt]
  (get (ctx :state) k dflt))

(defn state-set [ctx k v]
  (put (ctx :state) k v) v)

(defn log [ctx level msg]
  (when-let [ui (get ctx :ui)]
    (when (ui :log) ((ui :log) level msg))))

(defn info [ctx msg] (log ctx :info msg))
(defn warn [ctx msg] (log ctx :warn msg))
