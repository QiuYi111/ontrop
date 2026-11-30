# effects.janet -- fiber effects: the agent loop talks to the world only by
# yielding effect tuples, never by calling the network or the filesystem.
#
# Janet's `signal` user signals are non-resumable, but `yield` is a fully
# resumable one-shot continuation. That is exactly the primitive an algebraic
# effect handler needs: the loop suspends with [:effect tag payload], the
# scheduler runs the interceptor chain, and resumes the same fiber with the
# result. Consequently an agent turn is a value you can marshal, branch, and
# resume (see snapshot.janet).

(import ./harness :as h)

(defn emit
  "Suspend the current fiber and ask the harness to handle an effect."
  [tag payload]
  (yield [:effect tag payload]))

(defmacro effect
  "Sugar: (effect :llm/complete opts)"
  [tag payload]
  ~(yield [:effect ,tag ,payload]))

(defn effect? [v]
  (and (tuple? v) (= 3 (length v)) (= :effect (v 0))))

(defn- resume! [fiber value has-value?]
  (def r (if has-value?
           (protect (resume fiber value))
           (protect (resume fiber))))
  (if (r 0) (r 1) (error (r 1))))

(defn run-fiber
  "Drive `fiber` to completion, dispatching every effect it emits through
  `ctx`'s handler chain. Returns the fiber's return value.

  opts:
    :budget      max effects before aborting (default 200000)
    :initial     value to resume a restored fiber with (skips the first resume)
    :on-effect   (fn [ctx tag payload fiber]) called before dispatch; the
                 suspension point where snapshots are taken

  This function *is* the scheduler: the loop it drives contains no I/O."
  [ctx fiber &opt opts]
  (def opts (if (number? opts) {:budget opts} (or opts @{})))
  (def limit (or (opts :budget) 200000))
  (def has-initial? (not (nil? (some |(= :initial $) (keys opts)))))
  (var v (if has-initial?
           (resume! fiber (opts :initial) true)
           (resume! fiber nil false)))
  (var steps 0)
  (while true
    (def st (fiber/status fiber))
    (cond
      (= st :dead)
      (break)

      (= st :pending)
      (do
        (++ steps)
        (when (> steps limit)
          (error (string "agent fiber exceeded effect budget (" limit " steps)")))
        (unless (effect? v)
          (error (string "agent fiber yielded a non-effect value: "
                         (string/format "%j" v))))
        (when-let [hook (opts :on-effect)]
          (hook ctx (v 1) (v 2) fiber))
        (def result (h/dispatch ctx (v 1) (v 2)))
        (set v (resume! fiber result true)))

      (do
        (error (string "agent fiber suspended with status " st
                       ": " (string/format "%j" v))))))
  v)

(defn spawn
  "Create a supervised agent fiber. The fiber captures its own ctx argument at
  creation time, so eventually-marshaled closures stay serializable."
  [ctx loop-fn & args]
  (fiber/new (fn [] (loop-fn ctx ;args))))
