(import ./harness :as t)
(import ../src/ontrop/line :as line)
(import ../src/ontrop/theme :as theme)

(theme/init! {:color false})

(defn- editor [&opt opts]
  (line/make (merge {:silent true} (or opts @{}))))

(defn- type [ed s]
  (each b s (line/handle! ed (string/from-bytes b))))

(t/test "insert, move and edit"
  (fn []
    (def e (editor))
    (type e "abc")
    (t/eq "abc" (line/value e))
    (line/handle! e :left)
    (line/handle! e "X")
    (t/eq "abXc" (line/value e))
    (line/handle! e :home)
    (line/handle! e "1")
    (t/eq "1abXc" (line/value e))
    (line/handle! e :end)
    (line/handle! e :backspace)
    (t/eq "1abX" (line/value e))
    (line/handle! e :home)
    (line/handle! e :delete)
    (t/eq "abX" (line/value e))))

(t/test "ctrl-a/e/k/u/w"
  (fn []
    (def e (editor))
    (type e "hello world")
    (line/handle! e :ctrl-a)
    (line/handle! e :ctrl-k)
    (t/eq "" (line/value e))
    (type e "one two")
    (line/handle! e :ctrl-w)
    (t/eq "one " (line/value e))
    (line/handle! e :ctrl-u)
    (t/eq "" (line/value e))))

(t/test "history up/down restores draft"
  (fn []
    (def e (editor))
    (each s ["first" "second"]
      (type e s)
      (line/handle! e :enter)
      (line/submit! e))
    (t/eq 2 (length (e :history)))
    (line/handle! e :up)
    (t/eq "second" (line/value e))
    (line/handle! e :up)
    (t/eq "first" (line/value e))
    (line/handle! e :down)
    (t/eq "second" (line/value e))
    (line/handle! e :down)
    (t/eq "" (line/value e))))

(t/test "completion menu and tab"
  (fn []
    (def e (editor {:complete (fn [buf cur]
                                [{:label "/help" :insert "/help " :summary "帮助"}
                                 {:label "/hello" :insert "/hello " :summary "hi"}] )}))
    (type e "/")
    (line/handle! e "h")
    (t/ok (e :menu))
    (t/eq 2 (length (e :menu)))
    (line/handle! e :down)
    (t/eq 1 (e :sel))
    (line/handle! e :tab)
    (t/eq "/hello " (line/value e))
    (t/eq nil (e :menu))))

(t/test "esc closes the menu, enter submits"
  (fn []
    (def e (editor {:complete (fn [buf cur] [{:label "x" :insert "x" :summary ""}])}))
    (type e "/")
    (t/ok (e :menu))
    (line/handle! e :esc)
    (t/eq nil (e :menu))
    (t/eq :submit (line/handle! e :enter))))

(t/test "session picker selects with arrows and Enter"
  (fn []
    (def chosen @{:v nil})
    (def e (editor))
    (line/set-picker! e
                      @[{:label "one" :value 1}
                        {:label "two" :value 2}]
                      (fn [item] (put chosen :v (item :value)))
                      "Pick")
    (t/ok (e :picker))
    (line/handle! e :down)
    (line/handle! e :enter)
    (t/eq 2 (chosen :v))
    (t/eq nil (e :picker))))

(t/test "picker Esc cancels without choosing"
  (fn []
    (def chosen @{:v nil})
    (def e (editor))
    (line/set-picker! e @[{:label "one" :value 1}]
                      (fn [item] (put chosen :v (item :value))))
    (line/handle! e :esc)
    (t/eq nil (e :picker))
    (t/eq nil (chosen :v))))

(t/test "unicode editing is codepoint safe"
  (fn []
    (def e (editor))
    (type e "中文")
    (line/handle! e :left)
    (line/handle! e :backspace)
    (t/eq "文" (line/value e))
    (line/handle! e :end)
    (line/handle! e "a")
    (t/eq "文a" (line/value e))))

(t/test "render draws prompt, buffer and ghost"
  (fn []
    (def out @"")
    (line/set-writer! (fn [s] (buffer/push-string out s)))
    (def e (editor {:silent false
                    :prompt (fn [] "P> ")
                    :complete (fn [buf cur] [{:label "hello" :insert "hello" :summary ""}])}))
    (type e "he")
    (line/render! e)
    (def s (string out))
    (t/ok (string/find "P> he" s))
    (t/ok (string/find "llo" s) "ghost completion")
    (line/set-writer! theme/out)))

(t/run "line")
