# harness.janet -- the world's smallest test harness (no deps).
#
#   (import ./harness :as t)
#   (t/test "json roundtrip" (fn [] (t/eq 1 1)))
#   (t/run)  ; prints results, exits 1 on failure

(def results @[])

(defn test [name f]
  (def r (protect (f)))
  (array/push results {:name name :ok (r 0) :err (if (r 0) nil (string (r 1)))}))

(defn eq [expected actual &opt msg]
  (unless (deep= expected actual)
    (error (string "expected " (string/format "%j" expected)
                   " got " (string/format "%j" actual)
                   (if msg (string " -- " msg) "")))))

(defn eq-approx [expected actual &opt eps msg]
  (def e (or eps 1e-6))
  (unless (<= (math/abs (- expected actual)) e)
    (error (string "expected ~" expected " got " actual
                   (if msg (string " -- " msg) "")))))

(defn ok [x &opt msg]
  (unless x (error (string "expected truthy" (if msg (string " -- " msg) "")))))

(defn not-ok [x &opt msg]
  (when x (error (string "expected falsy" (if msg (string " -- " msg) "")))))

(defn raises [f &opt pattern]
  (def r (protect (f)))
  (when (r 0)
    (error (string "expected an error, got " (string/format "%j" (r 1)))))
  (when pattern
    (def msg (string (r 1)))
    (unless (string/find pattern msg)
      (error (string "error message did not contain " pattern ": " msg))))
  (r 1))

(defn run [&opt title]
  (def failed (filter |(not ($ :ok)) results))
  (def n (length results))
  (def nf (length failed))
  (each r failed
    (printf "  FAIL %s\n        %s" (r :name) (r :err)))
  (printf "\n%s%d tests, %d passed, %d failed"
          (if title (string title ": ") "")
          n (- n nf) nf)
  (when (> nf 0) (os/exit 1))
  (when (= n 0) (printf "no tests ran") (os/exit 1)))
