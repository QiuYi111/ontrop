# self-evolve.janet -- live mods/*.janet self-evolution with :test & rollback.
#
#   .build/janet-1.43.1/build/janet examples/self-evolve.janet

(import ../src/main :as app)
(import ../src/kernel/core :as core)
(import ../src/kernel/mods :as mods)
(import ../src/mods/core/evolve :as evolve)

(def mods-dir (string "/tmp/ontrop-demo-mods-" (os/time)))
(def sess-dir (string "/tmp/ontrop-demo-sessions-" (os/time)))
(setdyn :ontrop/mods-dir mods-dir)
(setdyn :ontrop/session-dir sess-dir)

(def ctx (app/make-runtime {:profile :headless :overrides @{:provider :mock :model "mock"} :safe true}))

(print "baseline: regression scenarios on unmodified runtime")
(def base (evolve/evaluate ctx))
(print (string "  " (base :passed) "/" (base :total) " scenarios pass"))

(print "\npropose v1: a 4-line mod adding wordcount tool + :test assertion")
(def r1
  (mods/save-mod! ctx "wordcount"
                  "@{:name \"wordcount\"}
(add-tool! ctx {:name \"wordcount\" :description \"count words\"
                :parameters {:type \"object\" :properties @{}}
                :fn (fn [a _] (string (length (string/split \" \" (a :text)))))})"
                  {:test "(not (nil? (reg/get ctx :tools \"wordcount\")))"}))
(print "  v1 saved=" (r1 :ok) " -> tools: " (string/join (map string (core/reg/keys ctx :tools)) ", "))

(print "\npropose v2: adds shout tool on top of wordcount (v1 backed up in .history)")
(def r2
  (mods/save-mod! ctx "wordcount"
                  "(add-tool! ctx {:name \"wordcount\" :description \"count words\" :parameters {:type \"object\" :properties @{}} :fn (fn [a _] \"1\")})
(add-tool! ctx {:name \"shout\" :description \"uppercase\" :parameters {:type \"object\" :properties @{}} :fn (fn [a _] (string/upper (a :text)))})"))
(print "  v2 saved=" (r2 :ok) " -> tools: " (string/join (map string (core/reg/keys ctx :tools)) ", "))

(print "\npropose broken mod with :test gate -> rejected without touching live state")
(def bad
  (mods/save-mod! ctx "broken"
                  "(error \"broken mod\")"
                  {:test "true"}))
(print "  broken ok=" (bad :ok) " error=" (bad :error))

(print "\nrollback wordcount to v1: shout disappears, wordcount stays")
(mods/rollback-mod! ctx "wordcount")
(print "  live tools now: " (string/join (map string (core/reg/keys ctx :tools)) ", "))

(protect (os/execute ["/bin/rm" "-rf" mods-dir sess-dir] :p))
