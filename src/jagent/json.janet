# json.janet -- a dependency-free JSON encoder/decoder.
#
# Why hand-rolled? The whole point of jagent is a zero-dependency, single
# binary agent. JSON is the only wire format the LLM APIs agree on, so it
# lives in ~200 lines of Janet instead of dragging in spork.
#
# Conventions:
#   * JSON null decodes to `json/null` (the keyword :null), because Janet
#     tables cannot hold nil values. Encode :null (or nil) back to null.
#   * Decoded objects are tables with string keys.
#   * Encoding accepts tables/structs with keyword, symbol or string keys,
#     arrays, tuples, buffers and Janet numbers.

(def null :null)

(defn- fail [msg &opt i]
  (error (string "json: " msg (if i (string " (at byte " i ")") ""))))

(defn- ws? [b]
  (or (= b 0x20) (= b 0x09) (= b 0x0a) (= b 0x0d)))

(defn- skip-ws [s i]
  (var j i)
  (def n (length s))
  (while (and (< j n) (ws? (in s j)))
    (++ j))
  j)

(defn- hex-val [b]
  (cond
    (and (>= b 0x30) (<= b 0x39)) (- b 0x30)
    (and (>= b 0x41) (<= b 0x46)) (+ 10 (- b 0x41))
    (and (>= b 0x61) (<= b 0x66)) (+ 10 (- b 0x61))
    nil))

(defn- read-hex4 [s i]
  (var v 0)
  (for k 0 4
    (def b (in s (+ i k)))
    (def h (if (nil? b) nil (hex-val b)))
    (unless h (fail "invalid \\u escape" (+ i k)))
    (set v (+ (* v 16) h)))
  v)

(defn- push-utf8 [buf cp]
  (cond
    (< cp 0x80) (buffer/push-byte buf cp)
    (< cp 0x800)
    (do
      (buffer/push-byte buf (+ 0xc0 (band (brshift cp 6) 0x1f)))
      (buffer/push-byte buf (+ 0x80 (band cp 0x3f))))
    (< cp 0x10000)
    (do
      (buffer/push-byte buf (+ 0xe0 (band (brshift cp 12) 0x0f)))
      (buffer/push-byte buf (+ 0x80 (band (brshift cp 6) 0x3f)))
      (buffer/push-byte buf (+ 0x80 (band cp 0x3f))))
    (do
      (buffer/push-byte buf (+ 0xf0 (band (brshift cp 18) 0x07)))
      (buffer/push-byte buf (+ 0x80 (band (brshift cp 12) 0x3f)))
      (buffer/push-byte buf (+ 0x80 (band (brshift cp 6) 0x3f)))
      (buffer/push-byte buf (+ 0x80 (band cp 0x3f))))))

(defn- parse-string [s i]
  # i is the index of the opening quote. Returns [string next-index]
  (def buf (buffer/new 32))
  (var j (inc i))
  (def n (length s))
  (var done false)
  (while (not done)
    (when (>= j n) (fail "unterminated string" i))
    (def b (in s j))
    (cond
      (= b 0x22) (do (++ j) (set done true))
      (= b 0x5c)
      (do
        (++ j)
        (when (>= j n) (fail "unterminated escape" j))
        (def e (in s j))
        (++ j)
        (case e
          0x22 (buffer/push-byte buf 0x22)
          0x5c (buffer/push-byte buf 0x5c)
          0x2f (buffer/push-byte buf 0x2f)
          0x62 (buffer/push-byte buf 0x08)
          0x66 (buffer/push-byte buf 0x0c)
          0x6e (buffer/push-byte buf 0x0a)
          0x72 (buffer/push-byte buf 0x0d)
          0x74 (buffer/push-byte buf 0x09)
          0x75
          (do
            (def cp (read-hex4 s j))
            (+= j 4)
            (if (and (>= cp 0xd800) (<= cp 0xdbff))
              # surrogate pair
              (do
                (unless (and (< (+ j 1) n)
                             (= (in s j) 0x5c)
                             (= (in s (+ j 1)) 0x75))
                  (fail "lone high surrogate" j))
                (def lo (read-hex4 s (+ j 2)))
                (unless (and (>= lo 0xdc00) (<= lo 0xdfff))
                  (fail "invalid low surrogate" j))
                (+= j 6)
                (push-utf8 buf (+ 0x10000
                                 (* (- cp 0xd800) 0x400)
                                 (- lo 0xdc00))))
              (push-utf8 buf cp)))
          (fail (string "invalid escape \\" (string/from-bytes e)) j)))
      (< b 0x20) (fail "raw control character in string" j)
      (do (buffer/push-byte buf b) (++ j))))
  [(string buf) j])

(defn- parse-number [s i]
  (var j i)
  (def n (length s))
  (while (and (< j n)
              (let [b (in s j)]
                (or (and (>= b 0x30) (<= b 0x39))
                    (= b 0x2d) (= b 0x2b) (= b 0x2e)
                    (= b 0x65) (= b 0x45))))
    (++ j))
  (def tok (string/slice s i j))
  (def v (scan-number tok))
  (if (nil? v) (fail (string "invalid number " tok) i))
  [v j])

(defn- parse-value [s i]
  (def i (skip-ws s i))
  (def n (length s))
  (when (>= i n) (fail "unexpected end of input" i))
  (def b (in s i))
  (cond
    (= b 0x7b) # {
    (do
      (var j (skip-ws s (inc i)))
      (def obj @{})
      (if (and (< j n) (= (in s j) 0x7d))
        [obj (inc j)]
        (do
          (var running true)
          (while running
            (set j (skip-ws s j))
            (unless (and (< j n) (= (in s j) 0x22))
              (fail "expected object key" j))
            (def [k j2] (parse-string s j))
            (set j (skip-ws s j2))
            (unless (and (< j n) (= (in s j) 0x3a))
              (fail "expected ':'" j))
            (def [v j3] (parse-value s (inc j)))
            (put obj k v)
            (set j (skip-ws s j3))
            (when (>= j n) (fail "unterminated object" i))
            (def c (in s j))
            (cond
              (= c 0x2c) (++ j)
              (= c 0x7d) (do (++ j) (set running false))
              (fail "expected ',' or '}'" j)))
          [obj j])))

    (= b 0x5b) # [
    (do
      (var j (skip-ws s (inc i)))
      (def arr @[])
      (if (and (< j n) (= (in s j) 0x5d))
        [arr (inc j)]
        (do
          (var running true)
          (while running
            (def [v j2] (parse-value s j))
            (array/push arr v)
            (set j (skip-ws s j2))
            (when (>= j n) (fail "unterminated array" i))
            (def c (in s j))
            (cond
              (= c 0x2c) (++ j)
              (= c 0x5d) (do (++ j) (set running false))
              (fail "expected ',' or ']'" j)))
          [arr j])))

    (= b 0x22) (parse-string s i)
    (= b 0x74) # t
    (do
      (unless (= "true" (string/slice s i (+ i 4)))
        (fail "invalid literal" i))
      [true (+ i 4)])
    (= b 0x66) # f
    (do
      (unless (= "false" (string/slice s i (+ i 5)))
        (fail "invalid literal" i))
      [false (+ i 5)])
    (= b 0x6e) # n
    (do
      (unless (= "null" (string/slice s i (+ i 4)))
        (fail "invalid literal" i))
      [null (+ i 4)])
    (do (parse-number s i))))

(defn decode
  "Decode a JSON string into Janet data. Raises on malformed input.
  Returns a tuple [value unused-index]? No -- returns just the value if the
  input is fully consumed, else raises: consumers want strictness."
  [s]
  (def [v i] (parse-value s 0))
  (def i (skip-ws s i))
  (unless (= i (length s)) (fail "trailing garbage" i))
  v)

(defn decode-prefix
  "Decode the first complete JSON value in `s`. Returns [value next-index].
  Useful for newline-delimited JSON streams."
  [s &opt start]
  (parse-value s (or start 0)))

(defn- encode-string [buf s]
  (buffer/push-byte buf 0x22)
  (each b s
    (cond
      (= b 0x22) (buffer/push-string buf "\\\"")
      (= b 0x5c) (buffer/push-string buf "\\\\")
      (= b 0x0a) (buffer/push-string buf "\\n")
      (= b 0x0d) (buffer/push-string buf "\\r")
      (= b 0x09) (buffer/push-string buf "\\t")
      (< b 0x20) (buffer/push-string buf (string/format "\\u%04x" b))
      (buffer/push-byte buf b)))
  (buffer/push-byte buf 0x22))

(defn- key-string [k]
  (cond
    (keyword? k) (string k)
    (symbol? k) (string k)
    (string? k) k
    (number? k) (string k)
    (error (string "json: unsupported object key " (type k)))))

(defn- encode-number [buf x]
  (cond
    (not (number? x))
    (buffer/push-string buf (string x))
    (not (= x x)) # NaN
    (buffer/push-string buf "null")
    (or (= x math/inf) (= x (- math/inf)))
    (buffer/push-string buf "null")
    (and (= x (math/floor x)) (< (math/abs x) 1e15))
    (buffer/push-string buf (string/format "%.0f" x))
    (buffer/push-string buf (string/format "%.17g" x))))

(defn- encode-into [buf x]
  (case (type x)
    :nil (buffer/push-string buf "null")
    :boolean (buffer/push-string buf (if x "true" "false"))
    :number (encode-number buf x)
    :core/s64 (buffer/push-string buf (string x))
    :core/u64 (buffer/push-string buf (string x))
    :string (encode-string buf x)
    :symbol (encode-string buf (string x))
    :keyword (if (= x null)
               (buffer/push-string buf "null")
               (encode-string buf (string x)))
    :buffer (encode-string buf (string x))
    :array (do
             (buffer/push-byte buf 0x5b)
             (var first true)
             (each v x
               (unless first (buffer/push-byte buf 0x2c))
               (set first false)
               (encode-into buf v))
             (buffer/push-byte buf 0x5d))
    :tuple (encode-into buf (array ;x))
    :table (do
             (buffer/push-byte buf 0x7b)
             (def entries @[])
             (eachp [k v] x (array/push entries [(key-string k) v]))
             (sort-by first entries)
             (var first true)
             (each [k v] entries
               (unless first (buffer/push-byte buf 0x2c))
               (set first false)
               (encode-string buf k)
               (buffer/push-byte buf 0x3a)
               (encode-into buf v))
             (buffer/push-byte buf 0x7d))
    :struct (encode-into buf (struct/to-table x))
    (error (string "json: cannot encode " (type x)))))

(defn encode
  "Encode Janet data as a JSON string."
  [x]
  (def buf (buffer/new 128))
  (encode-into buf x)
  (string buf))

(defn encode-pretty [x &opt indent]
  (def ind (or indent "  "))
  (defn walk [buf x depth]
    (case (type x)
      :table (do
               (buffer/push-string buf "{\n")
               (def entries @[])
               (eachp [k v] x (array/push entries [(key-string k) v]))
               (sort-by first entries)
               (var first true)
               (each [k v] entries
                 (unless first (buffer/push-string buf ",\n"))
                 (set first false)
                 (repeat depth (buffer/push-string buf ind))
                 (encode-string buf k)
                 (buffer/push-string buf ": ")
                 (walk buf v (inc depth)))
               (buffer/push-byte buf 0x0a)
               (repeat depth (buffer/push-string buf ind))
               (buffer/push-byte buf 0x7d))
      :struct (walk buf (struct/to-table x) depth)
      :array (do
               (buffer/push-string buf "[\n")
               (var first true)
               (each v x
                 (unless first (buffer/push-string buf ",\n"))
                 (set first false)
                 (repeat (inc depth) (buffer/push-string buf ind))
                 (walk buf v (inc depth)))
               (buffer/push-byte buf 0x0a)
               (repeat depth (buffer/push-string buf ind))
               (buffer/push-byte buf 0x5d))
      (encode-into buf x)))
  (def buf (buffer/new 256))
  (walk buf x 0)
  (string buf))

(defn get-in
  "Safe nested lookup: (get-in obj [:a 0] default). Works on tables,
  structs, arrays and tuples."
  [obj ks &opt dflt]
  (var cur obj)
  (each k ks
    (set cur (cond
               (or (table? cur) (struct? cur)) (get cur k)
               (or (array? cur) (tuple? cur))
               (if (number? k) (get cur k) nil)
               nil))
    (when (nil? cur) (break)))
  (if (nil? cur) dflt cur))
