(import ./harness :as t)
(import ../src/ontrop/tools :as tools)
(import ../src/ontrop/harness :as h)
(import ../src/ontrop/util :as u)

(defn- ctx-for [dir]
  (def ctx (h/make-harness))
  (put ctx :config @{:cwd dir :tool-output-limit 40000})
  (put ctx :state @{:sandbox-caps (tools/sandbox-caps ctx)})
  (each tl (tools/core-tools) (h/add-tool ctx tl))
  ctx)

(defn- call [ctx name args]
  (def tool (h/tool ctx name))
  (def r (protect ((tool :fn) args ctx)))
  (if (r 0) (r 1) (error (r 1))))

(defn- content [x] (if (string? x) x (string (x :content))))
(defn- failed? [x] (and (or (table? x) (struct? x)) (x :is-error)))

(def ws (string "/tmp/ontrop-test-tools-" (os/time)))
(u/ensure-dir ws)

(t/test "read numbers lines with offset and limit"
  (fn []
    (u/write-file (string ws "/a.txt") "one\ntwo\nthree\nfour\n")
    (def ctx (ctx-for ws))
    (def out (call ctx "read" {:path "a.txt"}))
    (t/ok (string/find "1| one" out))
    (t/ok (string/find "4| four" out))
    (def part (call ctx "read" {:path "a.txt" :offset 2 :limit 2}))
    (t/ok (string/find "2| two" part))
    (t/ok (string/find "3| three" part))
    (t/not-ok (string/find "4| four" part))
    (def empty (call ctx "read" {:path "a.txt" :offset 99}))
    (t/ok (string/find "past the end" empty))))

(t/test "read lists directories and reports missing files"
  (fn []
    (u/ensure-dir (string ws "/sub"))
    (u/write-file (string ws "/sub/x.txt") "x")
    (def ctx (ctx-for ws))
    (def listing (call ctx "read" {:path "sub"}))
    (t/ok (string/find "sub" listing))
    (t/ok (string/find "x.txt" listing))
    (t/ok (failed? (call ctx "read" {:path "nope.txt"})))))

(t/test "write creates parent directories"
  (fn []
    (def ctx (ctx-for ws))
    (def r (call ctx "write" {:path "deep/dir/f.txt" :content "hello"}))
    (t/ok (string/find "wrote" r))
    (t/eq "hello" (u/read-file (string ws "/deep/dir/f.txt")))))

(t/test "edit requires uniqueness unless all=true"
  (fn []
    (u/write-file (string ws "/dup.txt") "aaa\naaa\n")
    (def ctx (ctx-for ws))
    (def bad (call ctx "edit" {:path "dup.txt" :old "aaa" :new "b"}))
    (t/ok (failed? bad))
    (t/ok (string/find "2 matches" (content bad)))
    (def ok (call ctx "edit" {:path "dup.txt" :old "aaa" :new "b" :all true}))
    (t/ok (string/find "2 replacements" ok))
    (t/eq "b\nb\n" (u/read-file (string ws "/dup.txt")))))

(t/test "edit missing text is an error"
  (fn []
    (u/write-file (string ws "/e.txt") "abc")
    (def ctx (ctx-for ws))
    (t/ok (failed? (call ctx "edit" {:path "e.txt" :old "zzz" :new "y"})))))

(t/test "peg edit replaces by pattern"
  (fn []
    (u/write-file (string ws "/p.txt") "id: 42\nid: 7\n")
    (def ctx (ctx-for ws))
    (def r (call ctx "edit" {:path "p.txt" :mode "peg"
                             :old "(some :d)" :new "N"}))
    (t/eq "id: N\nid: N\n" (u/read-file (string ws "/p.txt")))))

(t/test "grep literal and peg modes"
  (fn []
    (u/write-file (string ws "/g.txt") "alpha beta\ngamma alpha\n")
    (def ctx (ctx-for ws))
    (def lit (call ctx "grep" {:pattern "alpha" :path "g.txt"}))
    (t/ok (string/find "1:" lit))
    (t/ok (string/find "2:" lit))
    (def peg (call ctx "grep" {:pattern "(some \"gam\")" :path "g.txt" :mode "peg"}))
    (t/ok (string/find "2:" peg))
    (t/ok (string/find "no matches" (call ctx "grep" {:pattern "zzz" :path "g.txt"})))))

(t/test "bash captures output and exit code"
  (fn []
    (def ctx (ctx-for ws))
    (def out (call ctx "bash" {:command "echo hi; echo err >&2; exit 3"}))
    (t/ok (string/find "hi" out))
    (t/ok (string/find "err" out))
    (t/ok (string/find "exit: 3" out))))

(t/test "bash respects cwd and timeout"
  (fn []
    (def ctx (ctx-for ws))
    (u/write-file (string ws "/cwd.txt") "x")
    (def out (call ctx "bash" {:command "ls" :cwd ws}))
    (t/ok (string/find "cwd.txt" out))
    (def slow (call ctx "bash" {:command "sleep 3" :timeout 1}))
    (t/ok (failed? slow))
    (t/ok (string/find "timed out" (content slow)))))

(t/test "eval runs in the sandbox with capabilities"
  (fn []
    (def ctx (ctx-for ws))
    (def r (call ctx "eval" {:code "(+ 1 2)"}))
    (t/eq "=> 3" r)
    (def batched (call ctx "eval" {:code "(read \"a.txt\")"}))
    (t/ok (string/find "one" (content batched)))
    (def escape (call ctx "eval" {:code "(os/exit 1)"}))
    (t/ok (failed? escape))
    (t/ok (string/find "unknown symbol os/exit" (content escape)))))

(t/test "tool specs validate required fields"
  (fn []
    (each spec (tools/core-tools)
      (t/ok (spec :name))
      (t/ok (spec :description))
      (t/ok (or (table? (spec :parameters)) (struct? (spec :parameters))))
      (t/ok (function? (spec :fn))))
    (t/eq "read" ((tools/read-tool) :name))))

(t/run "tools")
