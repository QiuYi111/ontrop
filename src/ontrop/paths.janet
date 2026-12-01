# paths.janet -- XDG-aware locations, with the historical ~/.ontrop fallback.
#
# XDG_CONFIG_HOME/ontrop/config.janet
# XDG_DATA_HOME/ontrop/{sessions,snapshots,lineage,history}
# When the XDG variables are unset (the macOS default), ~/.ontrop is used.

(import ./util :as u)

(defn- env [k]
  (def v (os/getenv k))
  (if (and v (not (empty? v))) v nil))

(defn config-home []
  (if-let [x (env "XDG_CONFIG_HOME")]
    (string x "/ontrop")
    (string u/home "/.ontrop")))

(defn data-home []
  (if-let [x (env "XDG_DATA_HOME")]
    (string x "/ontrop")
    (string u/home "/.ontrop")))

(defn config-file [] (string (config-home) "/config.janet"))
(defn sessions [] (string (data-home) "/sessions"))
(defn snapshots [] (string (data-home) "/snapshots"))
(defn lineage [] (string (data-home) "/lineage"))
(defn history [] (string (data-home) "/history"))
