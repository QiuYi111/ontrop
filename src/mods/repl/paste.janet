(import ../../kernel/util :as u)
(import ../../kernel/paths :as paths)
(import ../../kernel/core :as core)
(import ./driver :as driver)

(setdyn :ontrop/ns "paste")

(def max-words 100)
(def keep-days 7)
(def keep-count 200)

(defn dir []
  (or (dyn :ontrop/paste-dir)
      (string (paths/data-home) "/pastes")))

(defn- cjk-cp? [cp]
  (or (and (>= cp 0x2e80) (<= cp 0xa4cf))
      (and (>= cp 0xac00) (<= cp 0xd7a3))
      (and (>= cp 0xf900) (<= cp 0xfaff))
      (and (>= cp 0xfe30) (<= cp 0xfe4f))
      (and (>= cp 0xff00) (<= cp 0xff60))
      (and (>= cp 0x20000) (<= cp 0x3fffd))))

(defn normalize
  "Paste payload -> canonical \"\\n\" line endings. CRLF first: replacing `\\r`
  before `\\r\\n` would turn one CRLF into two newlines."
  [s]
  (string/replace-all "\r" "\n" (string/replace-all "\r\n" "\n" (or s ""))))

(defn stats
  "Line count and word count. Lines count \"\\n\"; words = whitespace tokens,
  except a token containing CJK counts its CJK characters instead."
  [text]
  (def s (or text ""))
  (var lines 1)
  (var words 0)
  (var tok-cjk 0)
  (var tok-any false)
  (defn end-token []
    (when tok-any
      (set words (+ words (if (> tok-cjk 0) tok-cjk 1))))
    (set tok-any false)
    (set tok-cjk 0))
  (var i 0)
  (def n (length s))
  (while (< i n)
    (def b (in s i))
    (cond
      (= b 0x0a) (do (end-token) (++ lines) (++ i))
      (or (= b 0x20) (= b 0x09)) (do (end-token) (++ i))
      (do
        (def [len cp] (driver/utf8-step s i))
        (set tok-any true)
        (when (cjk-cp? cp) (++ tok-cjk))
        (set i (+ i len)))))
  (end-token)
  {:lines lines :words words :bytes n})

(defn should-collapse?
  "Multi-line paste, or a paste of at least `max-words` words."
  [text]
  (def st (stats (normalize text)))
  (or (> (st :lines) 1) (>= (st :words) max-words)))

(defn- safe-name []
  (def d (os/date))
  (string/format "paste-%04d%02d%02d-%02d%02d%02d-%06d.txt"
                 (d :year) (inc (d :month)) (d :month-day)
                 (d :hours) (d :minutes) (d :seconds)
                 (math/floor (* 1000000 (math/random)))))

(defn save!
  "Write `text` to the paste store; return the absolute path."
  [text]
  (def p (dir))
  (u/ensure-dir p)
  (var path nil)
  (var tries 0)
  (while (and (nil? path) (< tries 20))
    (++ tries)
    (def candidate (string p "/" (safe-name)))
    (when (not= :file (os/stat candidate :mode))
      (u/write-file candidate (or text ""))
      (set path candidate)))
  (unless path (error "could not allocate a paste file"))
  path)

(defn- paste-files
  "Newest first, as [{:path :mtime}]."
  []
  (def d (dir))
  (def r (protect (os/dir d)))
  (if (not (r 0))
    @[]
    (do
      (def out @[])
      (each name (r 1)
        (when (string/has-prefix? "paste-" name)
          (def full (string d "/" name))
          (def st (os/stat full))
          (when st (array/push out @{:path full :mtime (or (st :modified) 0)}))))
      (sort-by |(- ($ :mtime)) out))))

(defn cleanup!
  "Delete paste files older than `keep-days`, then trim to the newest `keep-count`."
  [&opt opts]
  (def o (or opts @{}))
  (def days (or (o :days) keep-days))
  (def count (or (o :count) keep-count))
  (def now (os/time))
  (var removed 0)
  (def kept @[])
  (each f (paste-files)
    (if (> (- now (f :mtime)) (* 86400 days))
      (do (when (protect (os/rm (f :path))) (++ removed)))
      (array/push kept f)))
  (when (> (length kept) count)
    (each f (slice kept count)
      (when (protect (os/rm (f :path))) (++ removed))))
  removed)

(defn collapse
  "Return `@/abs/path` for a long paste, or the text unchanged."
  [text]
  (def t (normalize text))
  (if (should-collapse? t)
    (do
      (def path (save! t))
      (protect (cleanup!))
      (string "@" path))
    t))

(defn init! [ctx]
  (protect (cleanup!))
  (core/reg/add! ctx :commands
                 {:name "pastes"
                  :group "agent"
                  :summary "长粘贴存放的目录、数量与清理"
                  :usage "/pastes [clean]"
                  :run (fn [_ args]
                         (def clean? (= "clean" (string/trim (string/join args " "))))
                         (def n (if clean? (cleanup!) nil))
                         (def files (paste-files))
                         (def total (reduce (fn [acc f] (+ acc (or ((os/stat (f :path)) :size) 0))) 0 files))
                         (string (dir)
                                 "\n  " (length files) " file(s), " (u/format-bytes total)
                                 (if n (string "\n  removed " n " file(s)") "")
                                 (when (and (not (empty? files)) (not clean?))
                                   (string "\n  newest: " ((first files) :path)))
                                 "\n  policy: keep " keep-days " days, max " keep-count " files"))}
                 "pastes")
  nil)
