# kernel/snapshot.janet -- execution-state time travel.
#
# Marshals {ctx, suspended fiber, pending effect} into a .jimage file.
# `take` and `resume` are late-bound `defun`s so `advice!` can attach
# external-world (Git / Entire) snapshots without touching the kernel.

(import ./util :as u)
(import ./paths :as paths)
(import ./effects :as effects)
(import ./core :as core)
(import ./env :as env)
(import ./sources :as sources)
(import ./json :as json)

(setdyn :ontrop/ns "snapshot")

(def- mod-env (curenv))

(def format-version 4)

(def default-transient-keys
  [:active-procs :builtins :agent :active-fiber :pending-effect :sandbox-caps
   :repl/live-env :repl/state :repl/driver-state :repl/theme-state :repl/md
   :repl/completion-state :active-picker :tool-outputs])

(defn registry
  "Returns [rev fwd] lookup tables for marshal/unmarshal."
  []
  (def fwd (merge (env-lookup root-env) (env-lookup mod-env)))
  (def rev @{})
  (eachp [sym v] fwd
    (def t (type v))
    (when (or (= t :cfunction) (= t :abstract) (= t :pointer) (= t :core/file) (= t :function))
      (put rev v sym)))
  [rev fwd])

(defn default-dir []
  (or (dyn :ontrop/snapshot-dir)
      (os/getenv "ONTROP_SNAPSHOT_DIR")
      (paths/snapshots)))

(defn snapshot-path [&opt tag]
  (u/ensure-dir (default-dir))
  (string (default-dir) "/" (or tag (string "snap-" (os/time))) ".jimage"))

(core/defun take
  "Marshal {ctx, suspended fiber, pending effect} to a file.
  Returns {:path :bytes :size}."
  [ctx fiber pending &opt opts]
  (def opts (or opts @{}))
  (def path (or (opts :path) (snapshot-path (opts :tag))))
  (def st (or (ctx :state) @{}))
  (def tkeys (array/concat @[] default-transient-keys (or (st :transient-keys) @[])))
  (def saved-st @{})
  (each k tkeys
    (when (has-key? st k)
      (put saved-st k (get st k))
      (put st k nil)))
  (def payload {:version format-version
                :created (os/time)
                :cwd (os/cwd)
                :ctx ctx
                :pending pending
                :fiber fiber
                :session-id (u/get-in ctx [:session :id])
                :session-head (u/get-in ctx [:session :head])})
  (def r (protect (marshal payload (first (registry)))))
  (eachp [k v] saved-st
    (put st k v))
  (unless (r 0)
    (error (string "snapshot failed: " (r 1))))
  (u/write-file path (string (r 1)))
  {:path path :size (length (r 1)) :bytes (r 1)})

(defn load
  "Load a snapshot .jimage from disk."
  [path &opt opts]
  (def raw (u/read-file path))
  (unless raw (error (string "no such snapshot " path)))
  (def [_ fwd] (registry))
  (def p (unmarshal raw fwd))
  (when (not= format-version (p :version))
    (error (string "snapshot format version mismatch: " (p :version) " != " format-version)))
  p)

(core/defun resume
  "Resume a loaded snapshot. Pass :branch true to clone ctx first,
  :live-ctx to run through an active runtime ctx, and :value to inject
  a different effect return value."
  [loaded &opt opts]
  (def opts (or opts @{}))
  (def base (loaded :ctx))
  (def ctx
    (if-let [live (opts :live-ctx)]
      live
      (if (opts :branch) (core/clone-ctx base) base)))
  (def r-opts @{})
  (if (has-key? opts :value)
    (put r-opts :initial (opts :value))
    (when-let [pend (loaded :pending)]
      (when (and (tuple? pend) (not= :none (pend 0)))
        (put r-opts :initial (core/dispatch ctx (pend 0) (pend 1))))))
  (when (opts :on-effect) (put r-opts :on-effect (opts :on-effect)))
  (effects/run-fiber ctx (loaded :fiber) r-opts))

(defn list-snapshots [&opt dir]
  (def d (or dir (default-dir)))
  (if (os/stat d :mode)
    (map (fn [n] {:name n :path (string d "/" n) :size (u/file-size (string d "/" n))})
         (sort (filter |(string/has-suffix? ".jimage" $) (os/dir d))))
    @[]))

(defn describe [path]
  (def p (load path))
  {:path path
   :created (p :created)
   :pending (p :pending)
   :session (p :session-id)
   :scopes (core/active-scopes)})
