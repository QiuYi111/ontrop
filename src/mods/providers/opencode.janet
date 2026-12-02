# mods/providers/opencode.janet -- OpenCode & DeepSeek gateway adapter.
#
# Registers 1M/262k model capability specs into :models/specs and intercepts
# :llm/request to inject `x-opencode-session` and DeepSeek thinking fields.

(import ../../kernel/core :as core)
(import ../../kernel/util :as u)

(defn- has-str? [s sub]
  (not (nil? (string/find sub (string/ascii-lower (or s ""))))))

(defn init! [ctx]
  (core/reg/add! ctx :models/specs
                 {:name :opencode-deepseek
                  :priority 100
                  :match (fn [m b _]
                           (and (has-str? m "deepseek")
                                (or (has-str? b "opencode") (has-str? m "v4"))))
                  :spec {:context-window 1000000
                         :context-budget 800000
                         :max-output 262144
                         :prompt-cache false}}
                 :opencode-deepseek)
  (core/reg/add! ctx :models/specs
                 {:name :opencode-generic
                  :priority 80
                  :match (fn [_ b _] (has-str? b "opencode"))
                  :spec {:context-window 200000
                         :context-budget 160000
                         :max-output 131072
                         :prompt-cache false}}
                 :opencode-generic)

  (core/intercept ctx :llm/request
                  (fn [req next c]
                    (def cfg (or (req :cfg) (c :config) @{}))
                    (def base (or (cfg :base-url) ""))
                    (def model (or (req :model) (cfg :model) ""))
                    (def opencode? (or (cfg :opencode-session) (has-str? base "opencode")))
                    (when opencode?
                      (def sid (or (cfg :opencode-session)
                                   (string "ontrop-" (or (u/get-in c [:session :id]) "anon"))))
                      (put (req :headers) "x-opencode-session" sid))
                    (def deepseek? (or (has-str? model "deepseek") (has-str? base "deepseek")))
                    (when deepseek?
                      (def effort (req :effort))
                      (def body (req :body))
                      (if (= (req :provider) :anthropic)
                        (cond
                          (= effort :off) (put body :thinking {:type :disabled})
                          (not (nil? effort))
                          (do
                            (put body :thinking {:type :enabled})
                            (put body :output_config
                                 {:effort (string (if (= effort :medium) :high effort))})))
                        (when (and effort (not= effort :off) (= effort :medium))
                          (put body :reasoning_effort "high"))))
                    (next req)))
  nil)
