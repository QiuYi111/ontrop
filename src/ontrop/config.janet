# config.janet -- layered configuration: defaults < file < env < call options.
#
# The file is Janet data (~/.ontrop/config.janet), so it is the same S-expression
# substrate as plugins, sessions and lineage records.

(import ./util :as u)

(def home-dir (string u/home "/.ontrop"))

(defn defaults []
  {:provider :openai
   :model "gpt-4.1-mini"
   :base-url "https://api.openai.com/v1"
   :api-key nil
   :max-tokens 4096
   :temperature 0.2
   :stream true
   :timeout 300
   :context-budget 48000
   :compact-keep 8
   :tool-output-limit 40000
   :max-steps 64
   :color true
   :transport :curl})

(defn config-path []
  (or (dyn :ontrop/config) (string home-dir "/config.janet")))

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
    (when (nil? (cfg :base-url)) (put cfg :base-url "https://api.anthropic.com")))
  (when-let [k (env-get @["DEEPSEEK_API_KEY"])]
    (put cfg :api-key k)
    (when (nil? (cfg :base-url)) (put cfg :base-url "https://api.deepseek.com/v1")))
  (when-let [k (env-get @["OPENROUTER_API_KEY"])]
    (put cfg :api-key k)
    (when (nil? (cfg :base-url)) (put cfg :base-url "https://openrouter.ai/api/v1")))
  cfg)

(defn merge-config [& tables]
  (def out @{})
  (each t tables
    (when t
      (eachp [k v] t
        (when (not (nil? v)) (put out k v)))))
  out)

(defn resolve [&opt overrides]
  (merge-config (defaults) (load-file) (from-env) overrides))

(defn provider-name [cfg]
  (def p (or (cfg :provider)
             (if (string/find "anthropic" (or (cfg :base-url) "")) :anthropic :openai)))
  (if (keyword? p) p (keyword p)))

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
