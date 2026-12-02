# kernel/paths.janet -- XDG-aware locations, with the ~/.ontrop fallback.

(import ./util :as u)

(defn- env [k]
  (def v (os/getenv k))
  (if (and v (not (empty? v))) v nil))

(defn config-home []
  (if-let [x (env "XDG_CONFIG_HOME")]
    (string x "/ontrop")
    (string (u/home) "/.ontrop")))

(defn data-home []
  (if-let [x (env "XDG_DATA_HOME")]
    (string x "/ontrop")
    (string (u/home) "/.ontrop")))

(defn config-file [] (string (config-home) "/config.janet"))
(defn mods-dir [] (string (config-home) "/mods"))
(defn init-file [] (string (config-home) "/init.janet"))
(defn sessions [] (string (data-home) "/sessions"))
(defn snapshots [] (string (data-home) "/snapshots"))
(defn history [] (string (data-home) "/history"))
(defn skills [] (string (config-home) "/skills"))
(defn instructions-file [] (string (config-home) "/AGENTS.md"))
