# setup.janet -- first-run model configuration.
#
# One question at a time, defaults in brackets, API key read with echo off and
# written to ~/.ontrop/config.janet (0600). Runs automatically on the first
# interactive launch when no key is configured; `ontrop setup` forces it.

(import ./util :as u)
(import ./config :as config)

(def presets
  @[@{:label "OpenAI" :provider :openai
      :base "https://api.openai.com/v1" :model "gpt-4.1-mini"}
    @{:label "Anthropic" :provider :anthropic
      :base "https://api.anthropic.com" :model "claude-sonnet-4-5"}
    @{:label "DeepSeek" :provider :openai
      :base "https://api.deepseek.com/v1" :model "deepseek-chat"}
    @{:label "OpenRouter" :provider :openai
      :base "https://openrouter.ai/api/v1" :model "openai/gpt-4.1-mini"}
    @{:label "Ollama (local, no key)" :provider :openai
      :base "http://127.0.0.1:11434/v1" :model "qwen2.5-coder" :local true}
    @{:label "Custom OpenAI-compatible endpoint" :provider :openai
      :base "" :model ""}
    @{:label "Custom Anthropic-compatible endpoint" :provider :anthropic
      :base "" :model ""}])

(defn needs?
  "True when the resolved config points at a network provider with no key."
  [cfg]
  (def p (config/provider-name cfg))
  (and (not= p :mock) (not= p :echo)
       (empty? (or (cfg :api-key) ""))))

(defn- out [s]
  (file/write stdout s)
  (file/flush stdout))

(defn- ask [msg dflt]
  (out (string msg (if (and dflt (not (empty? dflt)))
                     (string " [" dflt "]")
                     "")
            ": "))
  (def line (file/read stdin :line))
  (unless line (error "aborted"))
  (def v (string/trim line))
  (if (empty? v) (or dflt "") v))

(defn- tty? []
  (= 0 (os/execute ["/bin/sh" "-c" "test -t 0"] :p)))

(defn- ask-secret [msg]
  (out (string msg ": "))
  (def tty (tty?))
  (when tty (protect (os/execute ["/bin/sh" "-c" "stty -echo"] :p)))
  (def line (protect (file/read stdin :line)))
  (when tty (protect (os/execute ["/bin/sh" "-c" "stty echo"] :p)))
  (out "\n")
  (unless (line 0) (error "aborted"))
  (string/trim (or (line 1) "")))

(defn- write! [updates]
  (def cur (config/load-file))
  (def new @{})
  (eachp [k v] cur (put new k v))
  (eachp [k v] updates (when (not (nil? v)) (put new k v)))
  (config/save-file new))

(defn- wizard [cfg opts]
  (def opts (or opts @{}))
  (def cfg (config/resolve))
  (out "\nontrop needs a model endpoint. Pick one:\n\n")
  (for i 0 (length presets)
    (def p (presets i))
    (out (string "  " (inc i) ") " (p :label) "\n")))
  (out "\nprovider [1]: ")
  (def choice (string/trim (or (file/read stdin :line) "1")))
  (def idx (max 0 (min (dec (length presets))
                       (dec (or (scan-number choice) 1)))))
  (def p (presets idx))
  (def model (ask "model" (p :model)))
  (def base (if (and (p :base) (not (empty? (p :base))))
               (p :base)
               (ask "base url" "")))
  (def key
    (if (p :local)
      (do (out "no API key needed for a local endpoint\n") "")
      (ask-secret "api key (input hidden)")))
  (when (and (not (p :local)) (empty? key))
    (error "api key is required for a network provider"))
  (def effort
    (keyword (ask "reasoning effort (off/low/medium/high/max)" "high")))
  (unless (some |(= effort $) @[:off :low :medium :high :max])
    (error "effort must be off, low, medium, high or max"))
  (def path
    (write! {:provider (p :provider)
             :model model
             :base-url base
             :api-key key
             :effort effort}))
  (out (string "\nsaved " path "\n"
               "try: ontrop -p \"say hi\"\n"))
  path)

(defn run!
  "Interactive wizard. Returns the written config path, or nil when the user
  keeps an existing key."
  [&opt opts]
  (def opts (or opts @{}))
  (def cfg (config/resolve))
  (if (and (not (opts :force)) (not (needs? cfg)))
    (do
      (out (string "A model is already configured (" (cfg :provider) " / "
                   (cfg :model) "). Reconfigure? [y/N]: "))
      (def answer (string/trim (or (file/read stdin :line) "")))
      (if (some |(= (string/ascii-lower answer) $) @["y" "yes"])
        (wizard cfg opts)
        (do (out "kept existing configuration\n") nil)))
    (wizard cfg opts)))
