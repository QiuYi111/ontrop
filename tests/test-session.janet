(import ./harness :as t)
(import ../src/ontrop/session :as s)
(import ../src/ontrop/util :as u)

(t/test "append assigns ids, parents and timestamps"
  (fn []
    (def sess (s/make-session))
    (def a (s/append! sess :user {:content "a"}))
    (def b (s/append! sess :assistant {:content "b"}))
    (t/eq 1 (a :id))
    (t/eq nil (a :parent))
    (t/eq 2 (b :id))
    (t/eq 1 (b :parent))
    (t/eq 2 (sess :head))
    (t/ok (number? (a :ts)))))

(t/test "messages use provider-neutral roles"
  (fn []
    (def sess (s/make-session))
    (s/append! sess :user {:content "hi"})
    (s/append! sess :assistant {:content "" :tool-calls @[{:id "c1" :name "read"}]})
    (s/append! sess :tool {:call-id "c1" :name "read" :content "data" :is-error false})
    (def msgs (s/messages sess))
    (t/eq 3 (length msgs))
    (t/eq :user ((msgs 0) :role))
    (t/eq :assistant ((msgs 1) :role))
    (t/eq :tool ((msgs 2) :role))
    (t/eq "c1" ((msgs 2) :call-id))))

(t/test "fork branches without deleting history"
  (fn []
    (def sess (s/make-session))
    (s/append! sess :user {:content "root"})
    (s/append! sess :assistant {:content "branch A"})
    (s/fork sess 1 "B")
    (s/append! sess :user {:content "branch B"})
    (def msgs (s/messages sess))
    (t/eq @["root" "branch B"] (map |($ :content) msgs))
    (t/eq 4 (length (sess :events)) "append-only: fork adds a marker")))

(t/test "rewind jumps back and keeps the future"
  (fn []
    (def sess (s/make-session))
    (s/append! sess :user {:content "one"})
    (s/append! sess :assistant {:content "two"})
    (s/rewind sess 1 "redo")
    (s/append! sess :user {:content "three"})
    (t/eq @["one" "three"] (map |($ :content) (s/messages sess)))
    (t/eq 4 (length (sess :events)))))

(t/test "compaction replaces covered prefix"
  (fn []
    (def sess (s/make-session))
    (s/append! sess :user {:content "old question"})
    (s/append! sess :assistant {:content "old answer"})
    (def cut (s/append! sess :user {:content "newer"}))
    (s/append! sess :compaction {:summary "the summary" :covers (cut :id)})
    (s/append! sess :user {:content "latest"})
    (def msgs (s/messages sess))
    (t/eq :system ((msgs 0) :role))
    (t/ok (string/find "the summary" ((msgs 0) :content)))
    (t/eq @["latest"] (map |(when (= :user ($ :role)) ($ :content)) (slice msgs 1)))))

(t/test "persistence round trips"
  (fn []
    (def path (string "/tmp/ontrop-test-session-roundtrip-" (os/time) ".janetl"))
    (def sess (s/make-session {:file path}))
    (s/append! sess :user {:content "a\nb"})
    (s/append! sess :assistant {:content "中文 🙂"})
    (s/append! sess :tool {:name "read" :content "x" :is-error true})
    (def before (s/messages sess))
    (def loaded (s/load-session path))
    (t/eq 3 (length (loaded :events)))
    (t/eq before (s/messages loaded))
    (t/eq 3 (loaded :head))))

(t/test "tree marks the active branch"
  (fn []
    (def sess (s/make-session))
    (s/append! sess :user {:content "root"})
    (s/append! sess :assistant {:content "done"})
    (def txt (s/tree sess))
    (t/ok (string/find "user: root" txt))
    (t/ok (string/find "*" txt))))

(t/test "usage totals sum assistant usage"
  (fn []
    (def sess (s/make-session))
    (s/append! sess :assistant {:content "a" :usage {:in 10 :out 5}})
    (s/append! sess :assistant {:content "b" :usage {:in 7 :out 3}})
    (def u (s/usage-totals sess))
    (t/eq 17 (u :in))
    (t/eq 8 (u :out))
    (t/eq 2 (u :turns))))

(t/test "list-sessions finds logs"
  (fn []
    (def dir "/tmp/ontrop-test-sessions-list")
    (u/ensure-dir dir)
    (def sess (s/make-session {:file (string dir "/a.janetl")}))
    (s/append! sess :user {:content "x"})
    (def ls (s/list-sessions dir))
    (t/ok (some |(= "a.janetl" ($ :name)) ls))))

(t/test "branch! moves the log to a new file"
  (fn []
    (def orig (string "/tmp/ontrop-test-branch-a-" (os/time) ".janetl"))
    (def sess (s/make-session {:file orig}))
    (s/append! sess :user {:content "x"})
    (def f2 (s/branch! sess "-b"))
    (t/ok (not= f2 orig) "file changed")
    (t/ok (string/has-suffix? "-b.janetl" f2))
    (t/eq 1 (length ((s/load-session f2) :events)))))

(t/test "resolve-session by latest, prefix and path"
  (fn []
    (def d (string "/tmp/ontrop-resolve-" (os/time)))
    (u/ensure-dir d)
    (setdyn :ontrop/session-dir d)
    (def a (s/make-session {:id "s_alpha" :file (string d "/s_alpha.janetl")}))
    (s/append! a :user {:content "first"})
    (s/save-session a)
    (os/sleep 0.02)
    (def b (s/make-session {:id "s_beta" :file (string d "/s_beta.janetl")}))
    (s/append! b :user {:content "second"})
    (s/save-session b)
    (t/eq (string d "/s_beta.janetl") (s/resolve-session nil))
    (t/eq (string d "/s_beta.janetl") (s/resolve-session "s_bet"))
    (t/eq (string d "/s_alpha.janetl") (s/resolve-session (string d "/s_alpha.janetl")))
    (t/eq nil (s/resolve-session "s_nope"))
    (os/execute ["/bin/rm" "-rf" d] :p)))

(t/test "title derives from the first user prompt and can be renamed"
  (fn []
    (def s (s/make-session {}))
    (s/append! s :user {:content "Fix the login bug\nTrace the redirect"})
    (t/eq "Fix the login bug Trace the redirect" (s/title s))
    (s/set-title! s "Login redirect")
    (t/eq "Login redirect" (s/title s))))

(t/run "session")
