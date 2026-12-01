(import ./harness :as t)
(import ../src/ontrop/config :as config)
(import ../src/ontrop/util :as u)

(defn- with-envv [bindings f]
  (def old @{})
  (eachp [k v] bindings
    (put old k (os/getenv k))
    (if v (os/setenv k v) (os/setenv k nil)))
  (def r (protect (f)))
  (eachp [k v] old
    (if v (os/setenv k v) (os/setenv k nil)))
  (unless (r 0) (error (r 1)))
  (r 1))

(defn- tmp-file []
  (def d (string "/tmp/ontrop-config-" (os/time) "-" (math/floor (* 100000 (math/random)))))
  (u/ensure-dir d)
  (string d "/config.janet"))

(t/test "a provider API key does not override a file base URL"
  (fn []
    (def path (tmp-file))
    (config/save-file @{:provider :anthropic
                        :model "deepseek-v4.1-flash"
                        :base-url "https://gateway.example/anthropic"
                        :api-key "file-key"} path)
    (setdyn :ontrop/config path)
    (with-envv @{"DEEPSEEK_API_KEY" "env-key"} 
      (fn []
        (def cfg (config/resolve))
        (t/eq "https://gateway.example/anthropic" (cfg :base-url))
        (t/eq "env-key" (cfg :api-key))
        (t/eq :anthropic (cfg :provider))))))

(t/test "an explicit base URL env still wins"
  (fn []
    (def path (tmp-file))
    (config/save-file @{:provider :anthropic
                        :base-url "https://file.example"
                        :api-key "file-key"} path)
    (setdyn :ontrop/config path)
    (with-envv @{"DEEPSEEK_API_KEY" "env-key"
                "ONTROP_BASE_URL" "https://env.example"}
      (fn []
        (def cfg (config/resolve))
        (t/eq "https://env.example" (cfg :base-url))))))

(t/test "provider key implies its default base when no file base exists"
  (fn []
    (os/setenv "ONTROP_BASE_URL" nil)
    (os/setenv "OPENAI_BASE_URL" nil)
    (setdyn :ontrop/config (tmp-file))
    (with-envv @{"DEEPSEEK_API_KEY" "env-key"} 
      (fn []
        (def cfg (config/resolve))
        (t/eq "https://api.deepseek.com/v1" (cfg :base-url))))))

(t/run "config")
