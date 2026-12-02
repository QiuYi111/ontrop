# mods/core/config.janet -- layered configuration & extensible :models/specs registry.

(import ../../kernel/util :as u)
(import ../../kernel/paths :as paths)
(import ../../kernel/core :as core)

(setdyn :ontrop/ns "config")

(defn defaults []
  {:provider :openai
   :model "gpt-4.1-mini"
   :base-url "https://api.openai.com/v1"
   :api-key nil
   :headers @{}
   :extra-body @{}
   :max-tokens nil
   :context-budget nil
   :compact-keep 8
   :effort nil
   :temperature 0.2
   :stream true
   :timeout 300
   :tool-output-limit 40000
   :rlm true
   :rlm-budget 100000
   :max-steps 64
   :skill-dirs @[]
   :instruction-files @[]
   :color true
   :transport :curl})

(defn config-path []
  (or (dyn :ontrop/config) (paths/config-file)))

(defn load-file [&opt path]
  (def p (or path (config-path)))
  (def text (u/read-file p))
  (if (nil? text)
    @{}
    (do
      (def parsed (protect (parse text)))
      (if (not (parsed 0))
        (error (string "cannot parse " p ": " (parsed 1)))
        (do
          (def cfg (parsed 1))
          (unless (table? cfg)
            (error (string p " must contain a table literal, e.g. @{:provider :openai}")))
          cfg)))))

(defn- env-get [names]
  (var v nil)
  (each n names
    (when (nil? v) (set v (os/getenv n))))
  v)

(defn from-env []
  (def cfg @{})
  (when-let [p (env-get @["ONTROP_PROVIDER"])] (put cfg :provider (keyword p)))
  (when-let [m (env-get @["ONTROP_MODEL"])] (put cfg :model m))
  (when-let [b (env-get @["ONTROP_BASE_URL" "OPENAI_BASE_URL"])] (put cfg :base-url b))
  (when-let [cb (env-get @["ONTROP_CONTEXT_BUDGET"])]
    (when-let [n (scan-number cb)] (put cfg :context-budget n)))
  (when (env-get @["ONTROP_IPV4"]) (put cfg :ipv4 true))
  (when (env-get @["ONTROP_NO_PROXY"]) (put cfg :no-proxy true))

  (def explicit-key (env-get @["ONTROP_API_KEY"]))
  (def explicit-prov (cfg :provider))
  (if explicit-key
    (put cfg :api-key explicit-key)
    (do
      (def candidates
        @[[(env-get @["ANTHROPIC_API_KEY"]) :anthropic "https://api.anthropic.com"]
          [(env-get @["DEEPSEEK_API_KEY"]) :openai "https://api.deepseek.com/v1"]
          [(env-get @["OPENROUTER_API_KEY"]) :openai "https://openrouter.ai/api/v1"]
          [(env-get @["OPENAI_API_KEY"]) :openai "https://api.openai.com/v1"]])
      (each [k prov base] candidates
        (when (and k (nil? (cfg :api-key))
                   (or (nil? explicit-prov) (= explicit-prov prov)))
          (put cfg :api-key k)
          (when (nil? (cfg :provider)) (put cfg :provider prov))
          (when (nil? (cfg :base-url))
            (put cfg :base-url base)
            (put cfg :base-implied true))))))
  cfg)

(defn merge-config [& tables]
  (def out @{})
  (each t tables
    (when t
      (eachp [k v] t
        (when (not (nil? v)) (put out k v)))))
  out)

(core/defun resolve [&opt overrides]
  (def file (load-file))
  (def env (from-env))
  (def out (merge-config (defaults) file env overrides))
  (when (and (env :base-implied) (file :base-url))
    (put out :base-url (file :base-url)))
  out)

(defn provider-name [cfg]
  (def p (or (cfg :provider)
             (if (string/find "anthropic" (or (cfg :base-url) "")) :anthropic :openai)))
  (if (keyword? p) p (keyword p)))

(def default-model-specs
  @[{:name :deepseek-reasoner :priority 55
     :match (fn [m _ _] (string/find "deepseek-reasoner" m))
     :spec {:context-window 128000 :context-budget 100000 :max-output 65536 :prompt-cache false}}
    {:name :deepseek-chat :priority 50
     :match (fn [m _ _] (string/find "deepseek" m))
     :spec {:context-window 128000 :context-budget 100000 :max-output 8192 :prompt-cache false}}
    {:name :claude :priority 50
     :match (fn [m _ _] (string/find "claude" m))
     :spec {:context-window 200000 :context-budget 160000 :max-output 64000 :prompt-cache true}}
    {:name :gpt-4.1-5-gemini :priority 50
     :match (fn [m _ _] (or (string/find "gpt-4.1" m) (string/find "gpt-5" m) (string/find "gemini" m)))
     :spec {:context-window 1000000 :context-budget 800000 :max-output 32768 :prompt-cache false}}
    {:name :localhost :priority 40
     :match (fn [_ b _] (or (string/find "127.0.0.1" b) (string/find "localhost" b)))
     :spec {:context-window 32768 :context-budget 24000 :max-output 8192 :prompt-cache false}}
    {:name :anthropic-default :priority 30
     :match (fn [_ _ p] (= p :anthropic))
     :spec {:context-window 200000 :context-budget 160000 :max-output 32000 :prompt-cache true}}])

(def fallback-spec
  {:context-window 128000 :context-budget 100000 :max-output 32768 :prompt-cache false})

(core/defun model-info
  "Look up model capabilities from `:models/specs` registry on `ctx` (or `default-model-specs`)."
  [ctx cfg]
  (def model (string/ascii-lower (or (cfg :model) "")))
  (def base (string/ascii-lower (or (cfg :base-url) "")))
  (def prov (provider-name cfg))
  (def specs (if ctx (core/reg/list ctx :models/specs) default-model-specs))
  (def sorted (sort-by |(- (or ($ :priority) 50)) specs))
  (or (some (fn [entry]
              (when ((entry :match) model base prov)
                (entry :spec)))
            sorted)
      fallback-spec))

(core/defun effective-max-tokens [cfg &opt ctx]
  (or (cfg :max-tokens) ((model-info ctx cfg) :max-output)))

(core/defun effective-context-budget [cfg &opt ctx]
  (or (cfg :context-budget) ((model-info ctx cfg) :context-budget)))

(defn auto-effort [cfg]
  (when (string/find "deepseek" (string/ascii-lower (or (cfg :model) ""))) :high))

(core/defun effective-effort [cfg]
  (def e (or (cfg :effort) (auto-effort cfg)))
  (when e
    (def k (if (keyword? e) e (keyword e)))
    (if (some |(= k $) @[:off :low :medium :high :max]) k nil)))

(defn require-key [cfg]
  (def p (provider-name cfg))
  (when (and (not= p :mock) (not= p :echo) (empty? (or (cfg :api-key) "")))
    (error (string "no API key for provider " p ". Run `ontrop setup`, set api_key in "
                   (config-path) ", or export ONTROP_API_KEY / OPENAI_API_KEY / ANTHROPIC_API_KEY. "
                   "Offline: --provider mock/echo.")))
  cfg)

(defn save-file [cfg &opt path]
  (def p (or path (config-path)))
  (u/write-file p (string (string/format "%j" cfg) "\n"))
  (protect (os/execute ["/bin/chmod" "600" p] :p))
  p)

(defn init! [ctx]
  (each entry default-model-specs
    (core/reg/add! ctx :models/specs entry (entry :name)))
  nil)
