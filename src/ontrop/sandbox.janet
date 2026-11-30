# sandbox.janet -- capability-scoped evaluation, the native answer to
# "codemode" without embedding QuickJS.
#
# A sandbox is a fresh environment table with a nil prototype. It contains
# pure data/string functions and whatever tool capabilities the session grants.
# `compile` is deliberately *not* in the environment, so evaluated code cannot
# manufacture a second environment, and `import` is absent, so it cannot load
# os/, file/ or ffi. The compiler's special forms remain, which is why the
# sandbox is still a real Lisp -- just one with no ambient authority.

(import ./util :as u)
(import ./json :as json)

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
  @['when 'unless 'cond 'case 'match 'each 'eachp 'loop 'for 'while
    'if-not 'if-let 'when-let 'defn 'defn- 'and 'or
    '-> '->> '-?> '-?>> 'as-> 'default 'comment])

(defn make-env
  "Build the restricted compilation environment. `caps` maps names to
  functions the session explicitly grants (thin wrappers over tools).

  Crucially, the compiler resolves symbols through the environment table's
  prototype chain, so this table is the complete authority of the sandbox:
  anything absent here (os/*, file/*, import, compile, eval, marshal) is a
  compile-time error, not a runtime check."
  [&opt opts]
  (def opts (or opts @{}))
  (def base (table/setproto @{} nil))
  (def cur (curenv))
  (each sym value-symbols
    (when-let [b (get cur sym)] (put base sym b)))
  (each sym macro-symbols
    (when-let [b (get cur sym)] (put base sym b)))
  # printing goes to a buffer, never to stdout
  (def out (or (opts :out) (buffer/new 1024)))
  (put base 'print @{:value (fn [& xs] (print-into out xs) nil)})
  (put base 'printf @{:value (fn [fmt & xs]
                               (buffer/push-string out (string/format fmt ;xs)) nil)})
  (put base 'println @{:value (fn [& xs] (print-into out xs) nil)})
  (put base '*sandbox-out* @{:value out})
  (put base 'json/encode @{:value json/encode})
  (put base 'json/decode @{:value json/decode})
  # the sandbox proper: a child env so `def` in user code cannot pollute `base`
  (def env (table/setproto @{} base))
  (eachp [k v] (or (opts :caps) @{})
    (put env (if (string? k) (symbol k) k) @{:value v}))
  env)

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

(defn eval-code
  "Evaluate Janet source in a restricted env.

  opts:
    :caps     table of granted capability functions
    :out      a buffer to append printed output to
  Returns {:ok bool :value string :output string :error string}."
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
              (def env (make-env {:caps (opts :caps) :out out}))
              (def compiled (protect (compile ast env)))
              (def cfun (if (and (compiled 0) (function? (compiled 1))) (compiled 1) nil))
              (if (not cfun)
                (do
                  (def err (if (compiled 0) (compiled 1) (compiled 1)))
                  (put result :error
                       (string "compile error: "
                               (if (and (table? err) (err :error))
                                 (string (err :error) " (line " (err :line) ")")
                                 err)))
                  result)
                (do
                  (def f (fiber/new cfun :e))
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

(defn eval-code! [ctx code &opt opts]
  (eval-code code (merge {:caps (u/get-in ctx [:state :sandbox-caps] @{})} (or opts @{}))))

(defn format-result [res]
  (def buf (buffer/new 256))
  (when (and (res :output) (not (empty? (res :output))))
    (buffer/push-string buf (res :output))
    (unless (string/has-suffix? "\n" (res :output)) (buffer/push-byte buf 0x0a)))
  (if (res :error)
    (buffer/push-string buf (string "error: " (res :error)))
    (buffer/push-string buf (string "=> " (res :value))))
  (string buf))
