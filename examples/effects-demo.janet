# effects-demo.janet -- the micro-Cordis in ~60 lines.
#
#   janet examples/effects-demo.janet
#
# Shows: nothing is privileged; every capability is a reversible mount, and an
# unmount leaves the harness with exactly the authority it had before.

(import ../src/jagent/harness :as h)
(import ../src/jagent/effects :as e)
(import ../src/jagent/util :as u)

(def ctx (h/make-harness))

(defn rule [title]
  (print (string "\n" title))
  (print (string/repeat "-" (length title))))

(rule "1. mount a plugin: tool + interceptor + service")
(def plugin
  {:name :demo
   :version 1
   :description "a tool, an interceptor and a service"
   :setup
   (fn [ctx]
     (h/add-tool ctx
                 {:name "add"
                  :description "add two numbers"
                  :parameters {:type "object" :properties @{}}
                  :fn (fn [args ctx] (+ (args :a) (args :b)))})
     (h/handle ctx :tool/exec
               (fn [payload next ctx]
                 (def call (payload :call))
                 (def t (h/tool ctx (call :name)))
                 ((t :fn) (call :arguments) ctx)))
     (h/intercept ctx :tool/exec
                  (fn [payload next ctx]
                    (def call (payload :call))
                    (def out (next payload))
                    (string "audited[" (call :name) "] " out)))
     (h/handle ctx :greet (fn [payload next ctx] (string "hello " payload)))
     (h/provide ctx :answer 42)
     nil)})

(h/mount ctx plugin)
(print "tools:    " (string/join (h/tool-names ctx) ", "))
(print "service:  " (h/service ctx :answer))
(print "effects:  " (string/join (map string (sort (keys (ctx :handlers)))) ", "))

(rule "2. call the tool through the effect chain")
(def fiber (fiber/new (fn []
                        (def out (e/emit :tool/exec {:call {:name "add"
                                                            :arguments @{:a 2 :b 3}}}))
                        (def greeting (e/emit :greet "janet"))
                        [out greeting])))
(def [tool-result greeting] (e/run-fiber ctx fiber))
(print "tool result: " tool-result)
(print "effect:      " greeting)

(rule "3. the same fiber state can be resumed with a different world")
(def f2 (fiber/new (fn [] (string "world says: " (e/emit :greet "unknown")))))
(def first-pause (resume f2))
(print "suspended at: " (if (tuple? first-pause) (first-pause 1) first-pause))
(print "resumed with: " (e/run-fiber ctx f2 {:initial "injected"}))

(rule "4. unmount: LIFO cleanup, zero residue")
(h/unmount ctx :demo)
(print "tools:    " (if (empty? (h/tool-names ctx)) "(none)" (string/join (h/tool-names ctx) ", ")))
(print "service:  " (h/service ctx :answer))
(def g (protect (h/dispatch ctx :greet "x")))
(print "greet:    " (if (g 0) (g 1) (g 1)))

(rule "5. proof that there is no privileged kernel")
(def r (protect (h/dispatch ctx :llm/complete @{})))
(print "dispatching :llm/complete on a bare harness -> " (r 1))
(print "\nthe loop is just a function that emits effect tuples; remove every")
(print "plugin and the agent cannot even talk to a model. that is the whole")
(print "architecture.")
