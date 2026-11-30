(import ./harness :as t)
(import ../src/jagent/context :as c)
(import ../src/jagent/harness :as h)
(import ../src/jagent/ui :as ui)
(import ../src/jagent/session :as session)

(defn- ctx []
  (def ctx (h/make-harness))
  (put ctx :ui (ui/null-ui))
  (put ctx :config @{:context-budget 1000})
  (put ctx :session (session/make-session))
  ctx)

(t/test "system prompt contains identity, environment and tools"
  (fn []
    (def cx (ctx))
    (h/add-tool cx {:name "read" :description "read a file" :fn (fn [a c] 1)})
    (def p (c/system-prompt cx))
    (t/ok (string/find "jagent" p))
    (t/ok (string/find "working directory" p))
    (t/ok (string/find "- read: read a file" p))
    (t/ok (string/find "Janet notes" p))
    (t/ok (string/find "Sandbox" p))))

(t/test "prompt sections are configurable"
  (fn []
    (def cx (ctx))
    (put (cx :config) :prompt-sections [:identity])
    (put (cx :config) :prompt-extra "EXTRA RULES")
    (def p (c/system-prompt cx))
    (t/ok (string/find "EXTRA RULES" p))
    (t/not-ok (string/find "Janet notes" p))))

(t/test "estimate grows with content and tool calls"
  (fn []
    (def small (c/estimate @[{:role :user :content "hi"}]))
    (def big (c/estimate @[{:role :user :content (string/repeat "x" 4000)}]))
    (t/ok (> big small))
    (def with-tools (c/estimate @[{:role :assistant :content ""
                                   :tool-calls @[{:id "c1" :name "read"
                                                  :arguments @{:path "x"}}]}]))
    (t/ok (> with-tools 5))))

(t/test "truncate-compact is a no-op under budget"
  (fn []
    (def msgs @[{:role :system :content "sys"} {:role :user :content "hi"}])
    (t/eq msgs (c/truncate-compact msgs 100000))))

(t/test "truncate-compact keeps system and recent messages"
  (fn []
    (def msgs @[{:role :system :content "sys"}])
    (for i 0 30
      (array/push msgs {:role (if (even? i) :user :assistant)
                        :content (string "message " i " " (string/repeat "x" 50))}))
    (def out (c/truncate-compact msgs 100))
    (t/ok (< (length out) (length msgs)))
    (t/eq :system ((out 0) :role))
    (t/ok (string/find "compacted" ((out 1) :content)))
    (t/ok (string/find "message 29" ((last out) :content)))
    (t/ok (<= (c/estimate out) (max 600 (c/estimate msgs))))))

(t/test "needs-compaction? respects budget"
  (fn []
    (def cx (ctx))
    (put (cx :config) :context-budget 50)
    (t/ok (c/needs-compaction? cx @[{:role :user :content (string/repeat "x" 500)}]))
    (put (cx :config) :context-budget 100000)
    (t/not-ok (c/needs-compaction? cx @[{:role :user :content "hi"}]))))

(t/run "context")
