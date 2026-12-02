# mods/repl/prompt-line.janet -- modular status & prompt bar (:repl/prompt-segments).

(import ../../kernel/core :as core)
(import ../core/config :as config)
(import ./theme :as theme)

(setdyn :ontrop/ns "prompt-line")

(core/defun render [ctx &opt opts]
  (def opts (or opts @{}))
  (def parts @[])
  (each seg (sort-by |($ :order) (core/reg/list ctx :repl/prompt-segments))
    (def s ((seg :fn) ctx opts))
    (when (and s (not (empty? s)))
      (array/push parts s)))
  (string (string/join parts " ") " "))

(defn init! [ctx]
  (core/reg/add! ctx :repl/prompt-segments
                 {:name :brand :order 10
                  :fn (fn [_ _] (theme/bold (theme/green "ontrop")))}
                 :brand)
  (core/reg/add! ctx :repl/prompt-segments
                 {:name :status-budget :order 50
                  :fn (fn [c opts]
                        (def cfg (c :config))
                        (def model (or (cfg :model) "?"))
                        (def budget (config/effective-context-budget cfg c))
                        (def used (or (opts :tokens) 0))
                        (def pct (if (> budget 0) (/ used budget) 0))
                        (def usage (string (theme/human-tokens used) "/" (theme/human-tokens budget)))
                        (def status (opts :status))
                        (string (theme/dim "[")
                                (if status
                                  (theme/amber (string status))
                                  (theme/accent (theme/short-model model)))
                                (theme/dim " · ")
                                (if (>= pct 0.75) (theme/amber usage) (theme/dim usage))
                                (theme/dim "]")))}
                 :status-budget)
  (core/reg/add! ctx :repl/prompt-segments
                 {:name :chevron :order 90
                  :fn (fn [_ _] (theme/accent "❯"))}
                 :chevron)
  nil)
