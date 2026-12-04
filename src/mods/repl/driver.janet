
(import ../../kernel/core :as core)

(defn- capture [cmd &opt timeout]
  (def p (os/spawn ["/bin/sh" "-c" cmd] :p {:out :pipe}))
  (def out @"")
  (while true
    (def chunk (protect (ev/read (p :out) 4096 nil (or timeout 5))))
    (if (or (not (chunk 0)) (nil? (chunk 1))) (break)
      (buffer/push-string out (chunk 1))))
  (os/proc-wait p)
  (string out))

(defn clipboard-paste []
  (let [out (capture "pbpaste 2>/dev/null" 2)]
    (when (not (empty? out)) out)))

(defn clipboard-copy [text]
  (when (and text (not (empty? text)))
    (let [r (protect (os/spawn ["pbcopy"] :p {:in :pipe}))]
      (when (r 0)
        (def p (r 1))
        (ev/write (p :in) text)
        (ev/close (p :in))
        (os/proc-wait p)
        true))))

(defn utf8-step [s i]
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

(defn- decode-csi-u [esc-seq]
  (def [cp-s mod-s] (string/split ";" esc-seq))
  (def cp (scan-number (first (string/split ":" (or cp-s "")))))
  (def m (max 0 (dec (or (scan-number (first (string/split ":" (or mod-s "1")))) 1))))
  (cond
    (nil? cp) :esc
    (and (not= 0 (band m 8)) (or (= cp 118) (= cp 86))) :cmd-v
    (and (not= 0 (band m 8)) (or (= cp 99) (= cp 67))) :cmd-c
    (and (= 0 (band m 12)) (>= cp 32) (< cp 127)) (string/from-bytes cp)
    :else :esc))

(defn make-decoder []
  (var pending "")
  (var in-paste false)
  (def paste-buf (buffer/new 256))
  (defn decode-text [s]
    (def out @[])
    (var i 0)
    (def n (length s))
    (while (< i n)
      (if in-paste
        (let [end-idx (string/find "\x1b[201~" s i)]
          (if end-idx
            (do
              (buffer/push-string paste-buf (string/slice s i end-idx))
              (array/push out {:paste (string paste-buf)})
              (buffer/clear paste-buf)
              (set in-paste false)
              (set i (+ end-idx 6)))
            (do
              (if (> (- n i) 5)
                (do
                  (buffer/push-string paste-buf (string/slice s i (- n 5)))
                  (set pending (string/slice s (- n 5)))
                  (set i n))
                (do
                  (set pending (string/slice s i))
                  (set i n))))))
        (do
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
            (= b 0x0f) (do (array/push out :ctrl-o) (++ i))
            (= b 0x12) (do (array/push out :ctrl-r) (++ i))
            (= b 0x1b)
            (if (< (inc i) n)
              (do
                (def c (in s (inc i)))
                (cond
                  (= c 0x5b)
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
                        (if (and (= esc-seq "200") (= final 0x7e))
                          (do
                            (set in-paste true)
                            (buffer/clear paste-buf)
                            (set i (inc j)))
                          (do
                            (def key
                              (case final
                                0x41 :up 0x42 :down 0x43 :right 0x44 :left
                                0x48 :home 0x46 :end 0x5a :shift-tab
                                0x75 (decode-csi-u esc-seq)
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
                            (set i (inc j)))))))
                  (= c 0x4f)
                  (if (< (+ i 2) n)
                    (do
                      (def d (in s (+ i 2)))
                      (def key (case d 0x41 :up 0x42 :down 0x43 :right 0x44 :left
                                 0x48 :home 0x46 :end :esc))
                      (array/push out key)
                      (set i (+ i 3)))
                    (do (set pending (string/slice s i)) (set i n)))
                  (do (array/push out :esc) (++ i))))
              (do (set pending (string/slice s i)) (set i n)))
            (< b 0x20) (++ i)
            :else
            (do
              (def [len _] (utf8-step s i))
              (if (> (+ i len) n)
                (do (set pending (string/slice s i)) (set i n))
                (do (array/push out (string/slice s i (+ i len))) (set i (+ i len)))))))))
    out)
  (fn [chunk]
    (def s (string pending (or chunk "")))
    (set pending "")
    (decode-text s)))

(defn start-input [ch]
  (def proc (os/spawn ["/bin/cat"] :p {:out :pipe}))
  (def decode (make-decoder))
  (def handle @{:proc proc :alive true})
  (ev/go (fn []
           (var running true)
           (while running
             (def r (protect (ev/read (proc :out) 4096)))
             (if (or (not (r 0)) (nil? (r 1)))
               (set running false)
               (each key (decode (r 1))
                 (ev/give ch key))))
           (when (handle :alive) (ev/give ch :eof))))
  handle)

(defn stop-input! [handle]
  (when handle
    (put handle :alive false)
    (when-let [p (handle :proc)]
      (protect (os/proc-kill p))
      (protect (os/proc-wait p)))))

(defn cut-ansi [s maxw &opt enabled?]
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
    (when enabled? (buffer/push-string out "\x1b[0m")))
  (string out))

(defn cut-display [s maxw]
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

(def- ds @{:tty nil :saved nil :width 100})

(defn tty? []
  (when (nil? (ds :tty))
    (put ds :tty (os/isatty stdin)))
  (ds :tty))

(defn ensure-width []
  (when (tty?)
    (def raw (string/trim (capture "stty size </dev/tty 2>/dev/null || stty size" 2)))
    (def parts (string/split " " (string/trim raw)))
    (def cols (if (> (length parts) 1) (scan-number (get parts 1)) nil))
    (when (and (number? cols) (> cols 20)) (put ds :width cols)))
  (ds :width))

(defn width [] (ds :width))

(defn raw! []
  (when (tty?)
    (put ds :saved (string/trim (capture "stty -g" 2)))
    # macOS maps Ctrl+O (0x0f) to VDISCARD by default, so the byte never
    # reaches us in canonical mode and `stty raw` alone does not clear the
    # cchars entry. Drop discard explicitly; `restore!` restores `stty -g`.
    (os/execute ["/bin/sh" "-c" "stty raw -echo opost onlcr discard undef"] :p)
    (file/write stdout "\x1b[?2004h")
    (file/flush stdout)
    (ensure-width)
    true))

(defn restore! []
  (when (tty?)
    (file/write stdout "\x1b[?2004l")
    (file/flush stdout)
    (when-let [s (ds :saved)]
      (os/execute ["/bin/sh" "-c" (string "stty " s)] :p)))
  nil)

(defn init! [ctx]
  (put (ctx :state) :repl/driver-state ds)
  (core/on-dispose! (fn []
                      (put ds :tty nil)
                      (put ds :saved nil)
                      (put (ctx :state) :repl/driver-state nil)))
  nil)
