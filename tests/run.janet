# run.janet -- run every E2E test suite in its own Janet process and summarize.

(import ../src/kernel/util :as u)

(def janet-bin
  (or (os/getenv "JANET")
      (if (os/stat ".build/janet-1.43.1/build/janet" :mode)
        ".build/janet-1.43.1/build/janet"
        "janet")))

(def skip @["harness.janet" "run.janet"])

(def files
  (sort (filter (fn [n]
                  (and (string/has-suffix? ".janet" n)
                       (not (some |(= $ n) skip))))
                (os/dir "tests"))))

(var failed 0)
(def results @[])

(each f files
  (def path (string "tests/" f))
  (def p (os/spawn [janet-bin path] :p {:out :pipe :err :out}))
  (def out @"")
  (while true
    (def chunk (ev/read (p :out) 65536))
    (if (nil? chunk) (break) (buffer/push-string out chunk)))
  (def code (os/proc-wait p))
  (def text (string out))
  (def summary (last (filter |(string/find "tests," $) (u/lines text))))
  (array/push results {:file f :code code :text text :summary summary})
  (when (not= 0 code) (++ failed)))

(print "")
(each r results
  (printf "%-24s %s  %s"
          (r :file)
          (if (= 0 (r :code)) "ok  " "FAIL")
          (or (r :summary) "")))
(print "")
(print (if (= 0 failed)
         (string "all " (length results) " suites passed")
         (string failed " of " (length results) " suites failed")))
(when (not= 0 failed)
  (each r results
    (when (not= 0 (r :code))
      (print (string "\n--- " (r :file) " ---\n" (r :text)))))
  (os/exit 1))
