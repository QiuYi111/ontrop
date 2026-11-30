# plugins/evolution.janet -- mounts the self-evolution engine's tools.
(import ../jagent/evolve :as evolve)

(def plugin
  {:name :evolution
   :version 1
   :deps @[:core]
   :description "evidence-first self-evolution: propose, admit, commit, rollback"
   :setup evolve/mount})
