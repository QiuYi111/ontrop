
(import ./kernel/runtime :as rt)

(import ./mods/frontends/headless :as fe-headless)
(import ./mods/core/tools :as tools)
(import ./mods/core/evolve :as evolve)
(import ./kernel/core :as core)

(def VERSION rt/VERSION)

(defn embedded-modules
  "The `[scope-name init-fn]` pairs an embedded runtime adds to the portable set."
  []
  @[[:frontend/headless fe-headless/init!]])

(defn make-embedded-runtime
  "Build a ctx with no host capabilities installed.

  `o` accepts the same keys as `rt/make-runtime` plus:
    :modules     extra pairs appended after the headless frontend

  The caller is expected to have installed whatever storage/transport it has
  (see `kernel/util.janet`'s `install-*!` functions and
  `mods/core/llm.janet`'s `install-transport!`) before calling this, or to let
  every seam fall back to its pure-Janet path."
  [o]
  (def o (or o @{}))
  (rt/make-runtime
   (merge o {:profile (or (o :profile) :headless)
             :modules (array/concat @[]
                                    (embedded-modules)
                                    (or (o :modules) @[]))})))

(defn run-once
  "Convenience for a one-shot prompt: build the runtime, run one turn, return it.

  This is what a serial console or a cron-driven MCU task needs; there is no
  event loop and no terminal to own."
  [ctx input]
  (core/dispatch ctx :agent/turn {:input input}))
