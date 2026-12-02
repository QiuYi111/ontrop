# kernel/util.janet -- small shared helpers: files, ids, hashing, text, RNG.

(defn home [] (or (os/getenv "HOME") "/tmp"))

(defn seed-rng!
  "Seed Janet's PRNG once at startup so uid/temp names do not collide."
  []
  (def r (protect (os/cryptorand 8)))
  (if (and (r 0) (r 1))
    (math/seedrandom (r 1))
    (math/seedrandom (string (os/time) "-" (os/clock :monotonic)))))

(defn expand-home [p]
  (if (string/has-prefix? "~" p) (string (home) (string/slice p 1)) p))

(defn ensure-dir [path]
  (def p (expand-home path))
  (def abs? (string/has-prefix? "/" p))
  (var acc "")
  (each part (string/split "/" p)
    (when (not (empty? part))
      (set acc (if (empty? acc) part (string acc "/" part)))
      (def target (if abs? (string "/" acc) acc))
      (unless (os/stat target :mode) (os/mkdir target))))
  p)

(defn read-file
  "Read a file as a string, or nil when it does not exist."
  [path]
  (def path (expand-home path))
  (if (os/stat path :mode) (string (slurp path)) nil))

(defn write-file [path content]
  (def path (expand-home path))
  (def dir (string/split "/" path))
  (when (> (length dir) 1)
    (ensure-dir (string/join (slice dir 0 (dec (length dir))) "/")))
  (spit path content)
  path)

(defn append-file [path content]
  (def path (expand-home path))
  (def f (file/open path :a))
  (unless f (error (string "cannot open " path " for append")))
  (file/write f content)
  (file/close f)
  path)

(defn now []
  (os/time))

(defn iso-time [&opt t]
  (def d (os/date (or t (os/time))))
  (string/format "%04d-%02d-%02dT%02d:%02d:%02d"
                 (d :year) (inc (d :month)) (d :month-day)
                 (d :hours) (d :minutes) (d :seconds)))

(defn ago [t]
  (def s (math/floor (- (os/time) t)))
  (cond
    (< s 60) (string s "s ago")
    (< s 3600) (string (math/floor (/ s 60)) "m ago")
    (< s 86400) (string (math/floor (/ s 3600)) "h ago")
    (string (math/floor (/ s 86400)) "d ago")))

(var *counter* 0)

(defn uid [&opt prefix]
  (++ *counter*)
  (string (or prefix "") (os/time) "-" *counter* "-"
          (math/floor (* 1000000 (math/random)))))

(defn content-hash
  "Stable content hash (two 32-bit polynomials, 16 hex chars).
  Used for lineage ids and evidence pinning; not a cryptographic digest."
  [s]
  (var h1 5381)
  (var h2 0)
  (each b s
    (set h1 (mod (+ (* h1 33) b) 4294967296))
    (set h2 (mod (+ (* h2 65599) b) 4294967296)))
  (string/format "%08x%08x" h1 h2))

(defn token-estimate
  "Cheap token estimate tuned for mixed code/CJK text (~3.6 chars/token)."
  [s]
  (math/ceil (/ (length s) 3.6)))

(defn utf8-cut
  "Cut a string at a UTF-8 boundary <= n, so truncation never emits a partial
  code point (which would poison JSON and terminals)."
  [s n]
  (def n (min n (length s)))
  (var i 0)
  (while (< i n)
    (def b (in s i))
    (def need (cond
                (< b 0x80) 1
                (and (>= b 0xc0) (< b 0xe0)) 2
                (and (>= b 0xe0) (< b 0xf0)) 3
                (>= b 0xf0) 4
                1))
    (if (> (+ i need) n) (break) (+= i need)))
  (string/slice s 0 i))

(defn truncate
  "Middle-truncate long text so prompts keep head and tail."
  [s max &opt tag]
  (if (<= (length s) max)
    s
    (if (< max 80)
      (string (utf8-cut s max) "…")
      (do
        (def half (math/floor (/ (- max 40) 2)))
        (def head (utf8-cut s half))
        (string head
                "\n… [" (or tag "truncated") " "
                (- (length s) (* 2 half)) " chars] …\n"
                (utf8-cut (string/slice s (- (length s) half)) half))))))

(defn sh-quote [s]
  (string "'" (string/replace-all "'" "'\\''" s) "'"))

(defn lines [s]
  (def out @[])
  (var start 0)
  (var i 0)
  (def n (length s))
  (while (< i n)
    (when (= (in s i) 10)
      (array/push out (string/slice s start i))
      (set start (inc i)))
    (++ i))
  (when (< start n) (array/push out (string/slice s start n)))
  out)

(defn one-line [s &opt max]
  (def s (string/replace-all "\n" " " (string s)))
  (if max (utf8-cut s (min max (length s))) s))

(def ansi
  {:reset "\x1b[0m" :bold "\x1b[1m" :dim "\x1b[2m" :italic "\x1b[3m"
   :red "\x1b[31m" :green "\x1b[32m" :yellow "\x1b[33m" :blue "\x1b[34m"
   :magenta "\x1b[35m" :cyan "\x1b[36m" :gray "\x1b[90m"})

(defn color-enabled? []
  (and (dyn :ontrop/color) true))

(defn paint [style s]
  (if (color-enabled?)
    (string (get ansi style "") s (ansi :reset))
    (string s)))

(defn safe-str [x]
  (def r (protect (string x)))
  (if (r 0) (r 1) (string "<" (type x) ">")))

(defn deep-copy
  "Deep copy of plain data via marshal (no functions expected)."
  [x]
  (unmarshal (marshal x)))

(defn sorted-keys [tab]
  (sort (map string (keys tab))))

(var *which-cache* @{})

(defn shell-which [name]
  (if (get *which-cache* name)
    (get *which-cache* name)
    (do
      (def p (protect (os/spawn ["/bin/sh" "-c" (string "command -v " name " 2>/dev/null")] :p {:out :pipe})))
      (def found
        (if (p 0)
          (do
            (def out (protect (ev/read ((p 1) :out) 4096)))
            (protect (os/proc-wait (p 1)))
            (def v (if (and (out 0) (out 1)) (string/trim (string (out 1))) ""))
            (if (empty? v) nil v))
          nil))
      (when found (put *which-cache* name found))
      found)))

(defn file-size [path]
  (def st (os/stat path :size))
  (or st 0))

(defn format-bytes [n]
  (cond
    (< n 1024) (string n "B")
    (< n (* 1024 1024)) (string/format "%.1fK" (/ n 1024))
    (string/format "%.1fM" (/ n (* 1024 1024)))))

(defn get-in
  "Safe nested lookup across tables/structs/arrays."
  [obj ks &opt dflt]
  (var cur obj)
  (each k ks
    (set cur (cond
               (or (table? cur) (struct? cur)) (get cur k)
               (or (array? cur) (tuple? cur)) (if (number? k) (get cur k) nil)
               nil))
    (when (nil? cur) (break)))
  (if (nil? cur) dflt cur))

(defn keywordize
  "Recursively convert string keys (JSON objects) to keyword keys."
  [x]
  (cond
    (table? x)
    (do
      (def out @{})
      (eachp [k v] x
        (put out (if (string? k) (keyword k) k) (keywordize v)))
      out)
    (struct? x) (keywordize (struct/to-table x))
    (array? x) (map keywordize x)
    x))
