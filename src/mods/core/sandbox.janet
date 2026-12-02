# mods/core/sandbox.janet -- Janet evaluation environments (full by default, restricted optional).

(import ../../kernel/util :as u)
(import ../../kernel/json :as json)
(import ../../kernel/env :as env)
(import ../../kernel/core :as core)

(setdyn :ontrop/ns "sandbox")

(def max-code-length 200000)
(def max-output-length 40000)

(defn- print-into [buf args]
  (each a args
    (buffer/push-string buf (u/safe-str a))
    (buffer/push-byte buf 0x20))
  (buffer/push-byte buf 0x0a))

(def value-symbols
  @['+ '- '* '/ '% 'inc 'dec 'mod '= 'not= '< '> '<= '>= 'not
    'length 'in 'get 'put 'keys 'values 'pairs 'map 'filter 'reduce 'apply
    'array 'table 'struct 'tuple 'buffer 'range 'reverse 'slice 'sort 'sort-by
    'string 'symbol 'keyword 'type
    'number? 'string? 'array? 'table? 'nil? 'boolean? 'function?
    'error 'assert 'protect 'describe 'first 'last
    'string/format 'string/slice 'string/split 'string/join
    'string/find 'string/replace 'string/replace-all
    'string/trim 'string/triml 'string/trimr 'string/repeat
    'string/has-prefix? 'string/has-suffix?
    'string/ascii-lower 'string/ascii-upper
    'string/bytes 'string/from-bytes 'string/check-set
    'scan-number 'parse 'parse-all 'peg/match 'peg/compile
    'buffer/new 'buffer/push 'buffer/push-string 'buffer/push-byte
    'array/push 'array/pop 'array/concat 'array/remove 'array/insert 'array/slice
    'table/clone 'table/getproto 'table/setproto 'table/to-struct
    'math/floor 'math/ceil 'math/abs 'math/round 'math/sqrt 'math/pow 'math/random])

(def macro-symbols
  @['let 'try 'when 'unless 'cond 'case 'match 'each 'eachp 'loop 'for 'while
    'if-not 'if-let 'when-let 'defn 'defn- 'and 'or 'short-fn '++ '-- '+= '-=
    '-> '->> '-?> '-?>> 'as-> 'default 'comment])

(defn make-restricted-env
  "Optional capability-scoped environment (no os/, file/, net/, ffi, compile)."
  [&opt opts]
  (def opts (or opts @{}))
  (def base (table/setproto @{} nil))
  (def cur (curenv))
  (each sym value-symbols
    (when-let [b (get cur sym)] (put base sym b)))
  (each sym macro-symbols
    (when-let [b (get cur sym)] (put base sym b)))
  (def out (or (opts :out) (buffer/new 1024)))
  (put base 'print @{:value (fn [& xs] (print-into out xs) nil)})
  (put base 'printf @{:value (fn [fmt & xs]
                               (buffer/push-string out (string/format fmt ;xs)) nil)})
  (put base 'println @{:value (fn [& xs] (print-into out xs) nil)})
  (put base 'json/encode @{:value json/encode})
  (put base 'json/decode @{:value json/decode})
  (def e (table/setproto @{} base))
  (eachp [k v] (or (opts :caps) @{})
    (put e (if (string? k) (symbol k) k) @{:value v}))
  e)

(defn- serializable [x]
  (def r (protect (marshal x)))
  (r 0))

(defn describe-value [x]
  (cond
    (nil? x) "nil"
    (serializable x) (string/format "%j" x)
    :else (do
            (def r (protect (string x)))
            (if (r 0) (r 1) (string "<" (type x) ">")))))

(core/defun eval-code
  "Evaluate Janet source. Uses full Janet by default (with stdout captured
  and os/exit guarded); pass :restricted true for make-restricted-env."
  [code &opt opts]
  (def opts (or opts @{}))
  (def out (or (opts :out) (buffer/new 1024)))
  (def result @{:ok false :value "nil" :output "" :error nil})
  (if (> (length code) max-code-length)
    (do (put result :error (string "code too large (> " max-code-length " bytes)"))
        result)
    (do
      (def parsed (protect (parse (string "(do\n" code "\n)"))))
      (if (not (parsed 0))
        (do (put result :error (string "parse error: " (parsed 1))) result)
        (do
          (def ast (parsed 1))
          (if (nil? ast)
            (do (put result :ok true) result)
            (do
              (def e
                (if (opts :restricted)
                  (make-restricted-env {:caps (opts :caps) :out out})
                  (env/make-live-env {:extra (opts :caps)
                                      :capture-out out
                                      :block-exit true})))
              (def compiled (protect (compile ast e)))
              (def cfun (if (and (compiled 0) (function? (compiled 1))) (compiled 1) nil))
              (if (not cfun)
                (do
                  (def err (compiled 1))
                  (put result :error
                       (string "compile error: "
                               (if (and (table? err) (err :error))
                                 (string (err :error) " (line " (err :line) ")")
                                 err)))
                  result)
                (do
                  # fiber/new snapshots the dyn stack at creation time, so the
                  # scope must already be bound when the fiber is made.
                  (def pair (protect (with-dyns [:ontrop/scope :eval/rent]
                                       @[(fiber/new cfun :ep)])))
                  (def f (if (pair 0) ((pair 1) 0) (fiber/new cfun :ep)))
                  (def r (protect (resume f)))
                  (put result :output (string out))
                  (if (r 0)
                    (case (fiber/status f)
                      :dead
                      (do
                        (put result :ok true)
                        (put result :value (describe-value (r 1))))
                      :error
                      (do
                        (put result :error (string (r 1)))
                        (put result :value "nil"))
                      (do
                        (put result :error (string "code did not finish (fiber "
                                                   (fiber/status f) ")"))
                        (put result :value "nil")))
                    (do
                      (put result :error (string (r 1)))
                      (put result :value "nil")))
                  (when (> (length (result :output)) max-output-length)
                    (put result :output (u/truncate (result :output) max-output-length "output truncated")))
                  result)))))))))

(defn format-result [res]
  (def buf (buffer/new 256))
  (when (and (res :output) (not (empty? (res :output))))
    (buffer/push-string buf (res :output))
    (unless (string/has-suffix? "\n" (res :output)) (buffer/push-byte buf 0x0a)))
  (if (res :error)
    (buffer/push-string buf (string "error: " (res :error)))
    (buffer/push-string buf (string "=> " (res :value))))
  (string buf))
