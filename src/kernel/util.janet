
(defn fs-prim
  "Look up an injected filesystem primitive, or nil."
  [name]
  (when-let [fs (dyn :ontrop/fs)]
    (get fs name)))

(defn home [] (or (os/getenv "HOME") "/tmp"))

(defn stat
  "Filesystem metadata for `path`: :file, :directory or nil.
  Accepts the same trailing key as `os/stat` (`:mode`, `:size`, `:modified`)."
  [path &opt key]
  (if-let [f (fs-prim :stat)]
    (f path key)
    (os/stat path (or key :mode))))

(defn cwd []
  (if-let [f (fs-prim :cwd)]
    (f)
    (os/cwd)))

(defn cd
  "Change the process working directory, or a no-op when the host supplies its
  own `:cd`. An in-memory or LittleFS host has no meaningful process cwd, so it
  overrides this instead of the caller branching on the storage layer."
  [path]
  (if-let [f (fs-prim :cd)]
    (f path)
    (os/cd path)))

(defn list-dir
  "Directory entry names, unsorted; matches `os/dir`."
  [path]
  (if-let [f (fs-prim :list-dir)]
    (f path)
    (os/dir path)))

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
  (if-let [f (fs-prim :ensure-dir)]
    (do (f p) p)
    (do
      (def abs? (string/has-prefix? "/" p))
      (var acc "")
      (each part (string/split "/" p)
        (when (not (empty? part))
          (set acc (if (empty? acc) part (string acc "/" part)))
          (def target (if abs? (string "/" acc) acc))
          (unless (os/stat target :mode) (os/mkdir target))))
      p)))

(defn read-file
  "Read a file as a string, or nil when it does not exist."
  [path]
  (def path (expand-home path))
  (if-let [f (fs-prim :read-file)]
    (f path)
    (if (os/stat path :mode) (string (slurp path)) nil)))

(defn write-file [path content]
  (def path (expand-home path))
  (if-let [f (fs-prim :write-file)]
    (do (f path content) path)
    (do
      (def dir (string/split "/" path))
      (when (> (length dir) 1)
        (ensure-dir (string/join (slice dir 0 (dec (length dir))) "/")))
      (spit path content)
      path)))

(defn append-file [path content]
  (def path (expand-home path))
  (if-let [f (fs-prim :append-file)]
    (do (f path content) path)
    (do
      (def f (file/open path :a))
      (unless f (error (string "cannot open " path " for append")))
      (file/write f content)
      (file/close f)
      path)))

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

(var *shell-which-host* nil)

(defn shell-which
  "Resolve an external binary name to its path, or nil.

  The POSIX resolver is installed by the host entry point
  (`kernel/host-posix.janet` -> `install-shell-which!`), so this file compiles
  unchanged on a target without subprocesses. With no host resolver installed,
  every caller falls back to its pure-Janet path: `tools/grep` drops to
  `grep-scan`, `tools/glob` is already pure Janet, and `llm` reports that no
  HTTP client is available."
  [name]
  (cond
    *shell-which-host* (*shell-which-host* name)
    (dyn :ontrop/shell-which) (let [o (dyn :ontrop/shell-which)]
                               (if (function? o) (o name) nil))))

(var *grep-host* nil)

(defn grep-host
  "Return the host's external-search implementation, or nil.

  The implementation is `(opts) -> {:ok bool :tool :rg|:grep :out str :err str}`.
  `tools/grep` calls it only when it is installed and only for non-PEG searches;
  with nil it uses its pure-Janet `grep-scan`. That split is what lets
  `mods/core/tools.janet` compile without `os/spawn`."
  []
  *grep-host*)

(defn install-grep-host!
  "Attach `f` as the external-search implementation. Pass nil to detach."
  [f]
  (set *grep-host* f)
  true)

(defn install-shell-which!
  "Attach `f` as the host binary resolver. `f` must be a `name -> path|nil`
  function; pass nil to detach and restore the pure-Janet fallback path."
  [f]
  (set *shell-which-host* f)
  true)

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
