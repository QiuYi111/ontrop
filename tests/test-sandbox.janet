(import ./harness :as t)
(import ../src/jagent/sandbox :as s)

(t/test "evaluates and prints values"
  (fn []
    (def r (s/eval-code "(+ 1 2)"))
    (t/ok (r :ok))
    (t/eq "3" (r :value))
    (t/eq "" (r :output))))

(t/test "captures print output"
  (fn []
    (def r (s/eval-code "(print \"hello\") (print 42) :done"))
    (t/ok (r :ok))
    (t/ok (string/find "hello" (r :output)))
    (t/ok (string/find "42" (r :output)))
    (t/eq ":done" (r :value))))

(t/test "supports real janet: defn, loops, match, structs"
  (fn []
    (def r (s/eval-code
            "(defn fact [n] (if (< n 2) 1 (* n (fact (- n 1)))))
             (def xs (map fact [1 2 3 4 5]))
             (match (last xs) 120 :ok _ :bad)"))
    (t/ok (r :ok))
    (t/eq ":ok" (r :value))))

(t/test "has no access to os, file, net or ffi"
  (fn []
    (each code ["(os/exit 0)" "(file/open \"/etc/passwd\")" "(net/connect \"x\" 1)"
                "(ffi/open \"libc\" 1)"
                "(compile (parse \"(+ 1 2)\") (curenv))"
                "(import os)"
                "(eval-string \"(+ 1 2)\")"
                "(marshal 1)"
                "(dofile \"x\")"]
      (def r (s/eval-code code))
      (t/not-ok (r :ok) code)
      (t/ok (r :error) code))))

(t/test "does not leak through prototype or env tables"
  (fn []
    (def r (s/eval-code "(get (fiber/getenv (fiber/current)) 'os/exit)"))
    (t/not-ok (r :ok))
    (def r2 (s/eval-code "(get (table/getproto (curenv)) 'os/exit)"))
    (t/not-ok (r2 :ok))))

(t/test "capabilities are opt-in functions"
  (fn []
    (def calls @[])
    (def caps {"read" (fn [p] (array/push calls p) (string "content:" p))})
    (def r (s/eval-code "(read \"a.txt\")" {:caps caps}))
    (t/ok (r :ok))
    (t/ok (string/find "content:a.txt" (r :value)))
    (t/eq @["a.txt"] calls)
    (def r2 (s/eval-code "(write \"a\" \"b\")" {:caps caps}))
    (t/not-ok (r2 :ok))))

(t/test "runtime errors are reported, not raised"
  (fn []
    (def r (s/eval-code "(error \"boom\")"))
    (t/not-ok (r :ok))
    (t/ok (string/find "boom" (r :error)))
    (def r2 (s/eval-code "(+ 1 nil)"))
    (t/not-ok (r2 :ok))))

(t/test "syntax and compile errors are reported"
  (fn []
    (def r (s/eval-code "(+ 1"))
    (t/not-ok (r :ok))
    (t/ok (string/find "parse error" (r :error)))
    (def r2 (s/eval-code "(nonexistent-fn 1)"))
    (t/not-ok (r2 :ok))
    (t/ok (string/find "compile error" (r2 :error)))))

(t/test "output is truncated"
  (fn []
    (def r (s/eval-code "(each i (range 500) (print (string/repeat \"x\" 200)))"))
    (t/ok (r :ok))
    (t/ok (< (length (r :output)) 41000))))

(t/test "code size limit"
  (fn []
    (def big (string "(def x \"" (string/repeat "a" 200001) "\")"))
    (def r (s/eval-code big))
    (t/not-ok (r :ok))
    (t/ok (string/find "too large" (r :error)))))

(t/test "format-result renders output and value"
  (fn []
    (def r (s/eval-code "(print \"p\") 7"))
    (t/eq "p \n=> 7" (s/format-result r))))

(t/test "json bridge is available"
  (fn []
    (def r (s/eval-code "(json/decode (json/encode {:a 1}))"))
    (t/ok (r :ok))
    (t/eq "@{\"a\" 1}" (r :value))))

(t/run "sandbox")
