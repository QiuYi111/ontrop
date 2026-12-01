# config.janet -- layered configuration: defaults < file < env < call options.
#
# The file is Janet data (~/.ontrop/config.janet), so it is the same S-expression
# substrate as plugins, sessions and lineage records.

(import ./util :as u)
(import ./paths :as paths)

(defn defaults []
  {:provider :openai
   :model "gpt-4.1-mini"
   :base-url "https://api.openai.com/v1"
   :api-key nil
   :max-tokens nil
   :effort nil
   :temperature 0.2
   :stream true
   :timeout 300
   :context-budget 48000
   :compact-keep 8
   :tool-output-limit 40000
   :rlm true
   :rlm-budget 100000
   :max-steps 64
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
  (when-let [k (env-get @["ONTROP_API_KEY" "OPENAI_API_KEY"])] (put cfg :api-key k))
  (when-let [k (env-get @["ANTHROPIC_API_KEY"])]
    (put cfg :api-key k)
    (when (nil? (cfg :provider)) (put cfg :provider :anthropic))
    (when (nil? (cfg :base-url))
      (put cfg :base-url "https://api.anthropic.com")
      (put cfg :base-implied true)))
  (when-let [k (env-get @["DEEPSEEK_API_KEY"])]
    (put cfg :api-key k)
    (when (nil? (cfg :base-url))
      (put cfg :base-url "https://api.deepseek.com/v1")
      (put cfg :base-implied true)))
  (when (env-get @["ONTROP_IPV4"]) (put cfg :ipv4 true))
  (when (env-get @["ONTROP_NO_PROXY"]) (put cfg :no-proxy true))
  (when-let [k (env-get @["OPENROUTER_API_KEY"])]
    (put cfg :api-key k)
    (when (nil? (cfg :base-url))
      (put cfg :base-url "https://openrouter.ai/api/v1")
      (put cfg :base-implied true)))
  cfg)

(defn merge-config [& tables]
  (def out @{})
  (each t tables
    (when t
      (eachp [k v] t
        (when (not (nil? v)) (put out k v)))))
  out)

(defn resolve [&opt overrides]
  (def file (load-file))
  (def env (from-env))
  (def out (merge-config (defaults) file env overrides))
  # A provider key implies a base URL only when neither the file nor an
  # explicit ONTROP_BASE_URL chose one. Otherwise setting DEEPSEEK_API_KEY
  # would silently redirect a custom gateway to api.deepseek.com.
  (when (and (env :base-implied) (file :base-url))
    (put out :base-url (file :base-url)))
  out)

(defn provider-name [cfg]
  (def p (or (cfg :provider)
             (if (string/find "anthropic" (or (cfg :base-url) "")) :anthropic :openai)))
  (if (keyword? p) p (keyword p)))

(defn- model-lower [cfg]
  (string/ascii-lower (or (cfg :model) "")))

(defn auto-max-tokens
  "Output cap by endpoint family. Reasoning models on the OpenCode gateway
  allow hundreds of thousands of output tokens; 8k silently truncates them."
  [cfg]
  (def model (model-lower cfg))
  (def base (string/ascii-lower (or (cfg :base-url) "")))
  (cond
    (string/find "deepseek" model) 262144
    (string/find "claude" model) 64000
    (string/find "opencode" base) 131072
    (or (string/find "127.0.0.1" base) (string/find "localhost" base)) 8192
    (= (provider-name cfg) :anthropic) 32000
    :else 32768))

(defn effective-max-tokens [cfg]
  (or (cfg :max-tokens) (auto-max-tokens cfg)))

(defn auto-effort [cfg]
  (when (string/find "deepseek" (model-lower cfg)) :high))

(defn effective-effort [cfg]
  (def e (or (cfg :effort) (auto-effort cfg)))
  (when e
    (def k (if (keyword? e) e (keyword e)))
    (if (some |(= k $) @[:off :low :medium :high :max]) k nil)))

(defn require-key [cfg]
  (def p (provider-name cfg))
  (when (and (not= p :mock) (not= p :echo) (empty? (or (cfg :api-key) "")))
    (error (string "no API key for provider " p ". Run `ontrop setup`, set api_key in "
                   (config-path) ", or export OPENAI_API_KEY / ANTHROPIC_API_KEY. "
                   "Offline: --provider mock/echo.")))
  cfg)

(defn save-file [cfg &opt path]
  (def p (or path (config-path)))
  (u/write-file p (string (string/format "%j" cfg) "\n"))
  (protect (os/execute ["/bin/chmod" "600" p] :p))
  p)

(defn init-file [&opt path]
  (def p (or path (config-path)))
  (when (nil? (u/read-file p))
    (u/write-file p (string (string/format "%j"
                                           @{:provider :openai
                                             :model "gpt-4.1-mini"
                                             :base-url "https://api.openai.com/v1"
                                             :api-key ""
                                             :context-budget 48000}) "\n")))
  p)
