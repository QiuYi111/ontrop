(import ./harness :as t)
(import ../src/ontrop/live :as live)
(import ../src/ontrop/harness :as h)
(import ../src/ontrop/session :as session)

(defn- ctx []
  (def c (h/make-harness))
  (h/add-tool c {:name "echo" :description "e" :fn (fn [a c] 1)})
  (put c :session (session/make-session {}))
  c)

(t/test "evaluates ordinary Janet"
  (fn []
    (def r (live/eval-code (ctx) "(+ 1 2)"))
    (t/eq true (r :ok))
    (t/eq "3" (r :value))))

(t/test "sees the live harness through ctx and h/"
  (fn []
    (def c (ctx))
    (def r (live/eval-code c "(h/tool-names ctx)"))
    (t/ok (string/find "echo" (r :value)))
    (def r2 (live/eval-code c "(h/provide ctx :answer 42)"))
    (t/eq true (r2 :ok))
    (t/eq 42 (h/service c :answer))))

(t/test "can mutate state and read config"
  (fn []
    (def c (ctx))
    (put c :config @{:model "m"})
    (def r (live/eval-code c "(do (put (ctx :state) :x 7) ((ctx :state) :x))"))
    (t/eq "7" (r :value))
    (t/ok (string/find "\"m\"" ((live/eval-code c "((ctx :config) :model)") :value)))))

(t/test "tool functions are callable from live code"
  (fn []
    (def r (live/eval-code (ctx) "(echo @{})"))
    (t/eq true (r :ok))
    (t/eq "1" (r :value))
    (def r2 (live/eval-code (ctx) "(tool \"echo\" @{})"))
    (t/eq true (r2 :ok))))

(t/test "errors are returned, not raised"
  (fn []
    (def r (live/eval-code (ctx) "(error \"boom\")"))
    (t/eq false (r :ok))
    (t/ok (string/find "boom" (r :error)))
    (def r2 (live/eval-code (ctx) "(+ 1"))
    (t/eq false (r2 :ok))
    (t/ok (string/find "parse error" (r2 :error)))
    (def r3 (live/eval-code (ctx) "(nope 1)"))
    (t/eq false (r3 :ok))
    (t/ok (string/find "compile error" (r3 :error)))))

(t/test "render formats results and errors"
  (fn []
    (t/ok (string/find "=> 3" (live/render {:ok true :value "3"})))
    (t/ok (string/find "boom" (live/render {:ok false :error "boom"})))))

(t/run "live")
