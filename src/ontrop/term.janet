# term.janet -- the smallest terminal layer that supports a modern REPL.
#
# No C module, no ncurses, no readline. Raw mode is delegated to `stty`, and a
# `/bin/cat` child feeds stdin bytes into the ev loop (cat is unbuffered for
# tty input, which is what makes per-keystroke editing possible). All editing,
# completion, menus and painting live in line.janet.
#
# When stdin is not a tty (pipes, CI), none of this is used: the REPL falls
# back to line input and plain output.

(import ./theme :as theme)

(var *tty* nil)
(var *saved* nil)
(var *width* 100)

(defn- capture [cmd &opt timeout]
  (def p (os/spawn ["/bin/sh" "-c" cmd] :p {:out :pipe}))
  (def out @"")
  (while true
    (def chunk (protect (ev/read (p :out) 4096 nil (or timeout 5))))
    (if (or (not (chunk 0)) (nil? (chunk 1))) (break)
      (buffer/push-string out (chunk 1))))
  (os/proc-wait p)
  (string out))

(defn tty?
  "Is stdin a terminal?"
  []
  (if (nil? *tty*)
    (set *tty* (= 0 (os/execute ["/bin/sh" "-c" "test -t 0"] :p)))
    *tty*))

(defn ensure-width []
  (def raw (string/trim (capture "stty size" 2)))
  (def parts (string/split " " (string/trim raw)))
  (def cols (if (> (length parts) 1) (scan-number (get parts 1)) nil))
  (when (and (number? cols) (> cols 20)) (set *width* cols))
  *width*)

(defn width [] *width*)

(defn raw!
  "Put the terminal into raw/no-echo mode. Returns false (and changes nothing)
  when stdin is not a tty."
  []
  (when (tty?)
    (set *saved* (string/trim (capture "stty -g" 2)))
    (os/execute ["/bin/sh" "-c" "stty raw -echo opost onlcr"] :p)
    (ensure-width)
    true))

(defn restore! []
  (when (and (tty?) *saved*)
    (os/execute ["/bin/sh" "-c" (string "stty " *saved*)] :p))
  nil)

# ---------------------------------------------------------------------------
# width (CJK-aware, good enough for cursor placement)

(defn utf8-step
  "Return [byte-length codepoint] for the UTF-8 sequence at i."
  [s i]
  (def b (in s i))
  (def n (cond
           (< b 0x80) 1
           (and (>= b 0xc0) (< b 0xe0)) 2
           (and (>= b 0xe0) (< b 0xf0)) 3
           (>= b 0xf0) 4
           1))
  (var cp (cond
            (< b 0x80) b
            (and (>= b 0xc0) (< b 0xe0)) (band b 0x1f)
            (and (>= b 0xe0) (< b 0xf0)) (band b 0x0f)
            (band b 0x07)))
  (for k 1 n
    (when (< (+ i k) (length s))
      (set cp (bor (blshift cp 6) (band (in s (+ i k)) 0x3f)))))
  [n cp])

(defn codepoints [s]
  (def out @[])
  (var i 0)
  (def n (length s))
  (while (< i n)
    (def [len cp] (utf8-step s i))
    (array/push out [len cp])
    (set i (+ i len)))
  out)

(defn char-width [cp]
  (cond
    (< cp 0x20) 0
    (or (and (>= cp 0x0300) (<= cp 0x036f))
        (and (>= cp 0x200b) (<= cp 0x200f))
        (and (>= cp 0xfe00) (<= cp 0xfe0f))) 0
    (or (and (>= cp 0x1100) (<= cp 0x115f))
        (and (>= cp 0x2e80) (<= cp 0xa4cf))
        (and (>= cp 0xac00) (<= cp 0xd7a3))
        (and (>= cp 0xf900) (<= cp 0xfaff))
        (and (>= cp 0xfe30) (<= cp 0xfe6f))
        (and (>= cp 0xff00) (<= cp 0xff60))
        (and (>= cp 0xffe0) (<= cp 0xffe6))
        (and (>= cp 0x1f300) (<= cp 0x1faff))
        (and (>= cp 0x20000) (<= cp 0x3fffd))) 2
    (and (>= cp 0x1f1e6) (<= cp 0x1f1ff)) 2
    1))

(defn display-width [s]
  (var w 0)
  (each [_ cp] (codepoints s) (+= w (char-width cp)))
  w)

(defn strip-ansi [s]
  (def out (buffer/new (length s)))
  (var i 0)
  (def n (length s))
  (while (< i n)
    (def b (in s i))
    (if (= b 0x1b)
      (do
        (++ i)
        (when (and (< i n) (= (in s i) 0x5b))
          (++ i)
          (while (and (< i n) (let [c (in s i)] (or (< c 0x40) (> c 0x7e)))) (++ i))
          (++ i)))
      (do (buffer/push-byte out b) (++ i))))
  (string out))

# ---------------------------------------------------------------------------
# key decoding: raw bytes -> :enter / :left / ... / text chunks

(defn make-decoder []
  (var pending "")
  (defn decode-text [s]
    (def out @[])
    (var i 0)
    (def n (length s))
    (while (< i n)
      (def b (in s i))
      (cond
        (= b 0x0d) (do (array/push out :enter) (++ i))
        (= b 0x0a) (do (array/push out :enter) (++ i))
        (= b 0x09) (do (array/push out :tab) (++ i))
        (= b 0x7f) (do (array/push out :backspace) (++ i))
        (= b 0x08) (do (array/push out :backspace) (++ i))
        (= b 0x03) (do (array/push out :ctrl-c) (++ i))
        (= b 0x04) (do (array/push out :ctrl-d) (++ i))
        (= b 0x01) (do (array/push out :ctrl-a) (++ i))
        (= b 0x05) (do (array/push out :ctrl-e) (++ i))
        (= b 0x0b) (do (array/push out :ctrl-k) (++ i))
        (= b 0x15) (do (array/push out :ctrl-u) (++ i))
        (= b 0x17) (do (array/push out :ctrl-w) (++ i))
        (= b 0x0c) (do (array/push out :ctrl-l) (++ i))
        (= b 0x1b)
        (if (< (inc i) n)
          (do
            (def c (in s (inc i)))
            (if (= c 0x5b)
              (do
                (var j (+ i 2))
                (while (and (< j n)
                            (let [x (in s j)] (or (< x 0x40) (> x 0x7e))))
                  (++ j))
                (if (>= j n)
                  (do (set pending (string/slice s i)) (set i n))
                  (do
                    (def esc-seq (string/slice s (+ i 2) j))
                    (def final (in s j))
                    (def key
                      (case final
                        0x41 :up 0x42 :down 0x43 :right 0x44 :left
                        0x48 :home 0x46 :end 0x5a :shift-tab
                        0x7e (cond
                               (= esc-seq "3") :delete
                               (or (= esc-seq "1") (= esc-seq "7")) :home
                               (or (= esc-seq "4") (= esc-seq "8")) :end
                               :esc)
                        (cond
                          (string/find "C" esc-seq) :right
                          (string/find "D" esc-seq) :left
                          (string/find "A" esc-seq) :up
                          (string/find "B" esc-seq) :down
                          :esc)))
                    (when key (array/push out key))
                    (set i (inc j)))))
              (if (= c 0x4f)
                (do
                  (def d (in s (+ i 2)))
                  (def key (case d 0x41 :up 0x42 :down 0x43 :right 0x44 :left
                             0x48 :home 0x46 :end :esc))
                  (array/push out key)
                  (set i (+ i 3)))
                (do (array/push out :esc) (++ i)))))
          (do (array/push out :esc) (++ i)))
        (< b 0x20) (++ i)
        :else
        (do
          (def [len cp] (utf8-step s i))
          (if (> (+ i len) n)
            (do (set pending (string/slice s i)) (set i n))
            (do (array/push out (string/slice s i (+ i len))) (set i (+ i len)))))))
    (if (and (> (length s) 0) (= pending "")) nil)
    out)
  (fn [chunk]
    (def s (string pending (or chunk "")))
    (set pending "")
    (decode-text s)))

# ---------------------------------------------------------------------------
# async byte pump

(defn start-input
  "Spawn a cat child over stdin and feed decoded keys into channel `ch`.
  Returns the process (kill it on exit)."
  [ch]
  (def proc (os/spawn ["/bin/cat"] :p {:out :pipe}))
  (def decode (make-decoder))
  (ev/go (fn []
           (var running true)
           (while running
             (def r (protect (ev/read (proc :out) 4096 nil 3600)))
             (if (or (not (r 0)) (nil? (r 1)))
               (set running false)
               (each key (decode (r 1))
                 (ev/give ch key))))
           (ev/give ch :eof)))
  proc)

# ---------------------------------------------------------------------------
# painting primitives

(defn write [s] (theme/out s))

(defn erase-line [] (write "\r\x1b[2K"))

(defn erase-below [] (write "\x1b[J"))

(defn clear-screen []
  (write "\x1b[2J\x1b[H"))

(defn cut-ansi
  "Truncate an ANSI-styled string to maxw display cells, preserving escape
  sequences and appending an ellipsis when content was dropped."
  [s maxw]
  (def out (buffer/new (length s)))
  (var w 0)
  (var i 0)
  (def n (length s))
  (var cut false)
  (while (< i n)
    (def b (in s i))
    (if (= b 0x1b)
      (do
        (def start i)
        (++ i)
        (when (and (< i n) (= (in s i) 0x5b))
          (++ i)
          (while (and (< i n) (let [c (in s i)] (or (< c 0x40) (> c 0x7e)))) (++ i))
          (when (< i n) (++ i)))
        (buffer/push-string out (string/slice s start i)))
      (do
        (def [len cp] (utf8-step s i))
        (def cw (char-width cp))
        (if (> (+ w cw) (max 1 (- maxw 1)))
          (do (set cut true) (set i n))
          (do
            (buffer/push-string out (string/slice s i (+ i len)))
            (+= w cw)
            (set i (+ i len)))))))
  (when cut
    (buffer/push-string out "…")
    (when (theme/enabled?) (buffer/push-string out "\x1b[0m")))
  (string out))

(defn cut-display
  "Longest prefix of s whose display width is <= maxw (UTF-8 safe)."
  [s maxw]
  (var w 0)
  (var i 0)
  (def out (buffer/new (length s)))
  (while (< i (length s))
    (def [len cp] (utf8-step s i))
    (def cw (char-width cp))
    (if (> (+ w cw) maxw)
      (break)
      (do
        (buffer/push-string out (string/slice s i (+ i len)))
        (+= w cw)
        (set i (+ i len)))))
  (string out))
