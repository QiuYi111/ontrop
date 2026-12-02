# effects-demo.janet -- 4-primitive Live Janet + Scope in ~55 lines.
#
#   .build/janet-1.43.1/build/janet examples/effects-demo.janet

(import ../src/kernel/core :as core)
(import ../src/kernel/effects :as e)

(def ctx (core/make-ctx))

(defn rule [title]
  (print (string "\n" title))
  (print (string/repeat "-" (length title))))

(rule "1. load a scope: tool + interceptor + late-bound defun + advice!")
(core/scope :demo
  (core/defun calc [a b] (+ a b))
  (core/advice! 'calc (fn [orig a b] (* 10 (orig a b))))
  (core/reg/add! ctx :tools
                 {:name "add"
                  :description "add two numbers"
                  :parameters {:type "object" :properties @{}}
                  :fn (fn [args _] (calc (args :a) (args :b)))}
                 "add")
  (core/handle ctx :tool/exec
               (fn [payload _ c]
                 (def call (payload :call))
                 (def t (core/reg/get c :tools (call :name)))
                 ((t :fn) (call :arguments) c)))
  (core/intercept ctx :tool/exec
                  (fn [payload next _]
                    (def call (payload :call))
                    (string "audited[" (call :name) "] " (next payload))))
  (core/handle ctx :greet (fn [payload _ _] (string "hello " payload))))

(print "tools:    " (string/join (map string (core/reg/keys ctx :tools)) ", "))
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

(rule "4. dispose!: token-based cleanup, zero residue")
(core/dispose! :demo)
(def tn (map string (core/reg/keys ctx :tools)))
(print "tools:    " (if (empty? tn) "(none)" (string/join tn ", ")))
(def g (protect (core/dispatch ctx :greet "x")))
(print "greet:    " (g 1))
