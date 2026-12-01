(import ./harness :as t)
(import ../src/ontrop/sources :as sources)

(t/test "installed source tree is discoverable from the repo"
  (fn []
    (t/ok (sources/dir))
    (t/ok (some |(= "ontrop/harness.janet" $) (sources/list-files)))))

(t/test "read accepts src/ prefix and prints source"
  (fn []
    (def text (sources/read "src/ontrop/loop.janet"))
    (t/ok (string/find "defn loop-fn" text))
    (t/ok (string/find "defn loop-fn" (sources/read "ontrop/loop.janet")))))

(t/test "find locates definitions"
  (fn []
    (t/ok (string/find "add-tool" (sources/find "add-tool" 5)))))

(t/test "path traversal is rejected"
  (fn []
    (t/raises (fn [] (sources/read "../etc/passwd")) "invalid source path")))

(t/run "sources")
