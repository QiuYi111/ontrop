# snapshot.janet -- execution-state time travel.
#
# Janet can marshal a *suspended fiber*, closures and environment tables. The
# scheduler is parked at a `(yield [:effect tag payload])`, so a snapshot taken
# there captures the whole live continuation, not a transcript that has to be
# replayed. Restore resumes the same fiber with a different effect result --
# a branch in execution space, not just in message space.
#
# C functions and abstract values are pinned through the environment registry
# (env-lookup), which is exactly the "external handle lookup table" that
# marshal/unmarshal expects.

(import ./util :as u)
(import ./paths :as paths)
(import ./effects :as effects)
(import ./harness :as h)
(import ./session :as session)
(import ./json :as json)
(import ./config :as config)

(def format-version 1)

(defn registry
  "Returns [rev fwd]: rev maps values -> symbols (marshal), fwd maps
  symbols -> values (unmarshal)."
  []
  (def fwd (env-lookup (curenv)))
  (def rev @{})
  (eachp [sym v] fwd
    (def t (type v))
    (when (or (= t :cfunction) (= t :abstract) (= t :pointer))
      (put rev v sym)))
  [rev fwd])

(defn default-dir []
  (or (dyn :ontrop/snapshot-dir)
      (os/getenv "ONTROP_SNAPSHOT_DIR")
      (paths/snapshots)))

(defn snapshot-path [&opt tag]
  (u/ensure-dir (default-dir))
  (string (default-dir) "/" (or tag (string "snap-" (os/time))) ".jimage"))

(defn take
  "Marshal {ctx, suspended fiber, pending effect} to a file.
  opts: :path :tag :keep-ui
  Returns {:path :bytes :size}."
  [ctx fiber pending &opt opts]
  (def opts (or opts @{}))
  (def path (or (opts :path) (snapshot-path (opts :tag))))
  (def saved-ui (ctx :ui))
  (unless (opts :keep-ui) (put ctx :ui nil))
  # Commands are derived from plugins and may close over module environments;
  # they are cheap to rebuild on restore, so they stay out of the image.
  (def saved-commands (ctx :commands))
  (put ctx :commands @{})
  (def saved-setups @{})
  (eachp [name p] (ctx :plugins)
    (put saved-setups name (p :setup))
    (put p :setup nil))
  (def payload {:version format-version
                :created (os/time)
                :cwd (os/cwd)
                :ctx ctx
                :pending pending
                :fiber fiber
                :session-id (u/get-in ctx [:session :id])})
  (def r (protect (marshal payload (first (registry)))))
  (put ctx :ui saved-ui)
  (put ctx :commands saved-commands)
  (eachp [name p] (ctx :plugins)
    (when-let [setup (get saved-setups name)] (put p :setup setup)))
  (unless (r 0)
    (error (string "snapshot failed: " (r 1))))
  (u/write-file path (string (r 1)))
  {:path path :size (length (r 1)) :bytes (r 1)})

(defn load
  "Read a snapshot file and unmarshal it. Returns the payload."
  [path]
  (def bytes (u/read-file path))
  (unless bytes (error (string "no such snapshot " path)))
  (def [_ fwd] (registry))
  (def r (protect (unmarshal bytes fwd)))
  (unless (r 0)
    (error (string "cannot restore " path ": " (r 1))))
  (def payload (r 1))
  (unless (= format-version (payload :version))
    (error (string "snapshot version " (payload :version) " != " format-version)))
  payload)

(defn resume
  "Resume a restored snapshot.

  opts:
    :ui        UI table to install on the restored context
    :value     result for the effect the fiber was suspended on
    :on-effect hook, as in effects/run-fiber
    :branch    when true, move the session log to a new branch file

  Without :value the pending effect is dispatched again (deterministic replay).
  With :value the continuation receives a different world -- a true branch of
  live execution state."
  [payload &opt opts]
  (def opts (or opts @{}))
  (def ctx (payload :ctx))
  (when-let [ui (opts :ui)] (put ctx :ui ui))
  (when (opts :branch)
    (session/branch! (ctx :session)))
  (def pending (payload :pending))
  (def fiber (payload :fiber))
  (def fopts @{:on-effect (opts :on-effect) :budget (opts :budget)})
  (def has-value? (not (nil? (some |(= :value $) (keys opts)))))
  (def result
    (if has-value?
      (opts :value)
      (h/dispatch ctx (pending 0) (pending 1))))
  (put fopts :initial result)
  (effects/run-fiber ctx fiber fopts))

(defn fork-state
  "Restore twice with different effect results: two live continuations from
  the same instant. Returns [payload buffer] pairs without resuming."
  [path]
  [(load path) (load path)])

(defn list-snapshots [&opt dir]
  (def d (or dir (default-dir)))
  (if (os/stat d :mode)
    (map (fn [n] {:name n :path (string d "/" n) :size (u/file-size (string d "/" n))})
         (sort (os/dir d)))
    @[]))

(defn describe [path]
  (def p (load path))
  {:path path
   :created (p :created)
   :pending (p :pending)
   :session (p :session-id)
   :plugins (u/get-in (p :ctx) [:order] @[])})
