(import ./harness :as t)
(import ../src/jagent/json :as json)

(t/test "encode scalars"
  (fn []
    (t/eq "null" (json/encode nil))
    (t/eq "null" (json/encode json/null))
    (t/eq "true" (json/encode true))
    (t/eq "42" (json/encode 42))
    (t/eq "1.5" (json/encode 1.5))
    (t/eq "\"hi\"" (json/encode "hi"))
    (t/eq "\"kw\"" (json/encode :kw))
    (t/eq "[]" (json/encode @[]))
    (t/eq "{}" (json/encode @{}))))

(t/test "encode composites"
  (fn []
    (t/eq @{"a" 1 "b" @[1 2]} (json/decode (json/encode {:a 1 :b @[1 2]})))
    (t/eq json/null (json/get-in (json/decode (json/encode {:a json/null})) ["a"]))
    (t/eq "[1,\"x\",true,null]" (json/encode @[1 "x" true json/null]))))

(t/test "string escaping"
  (fn []
    (t/eq "\"a\\nb\"" (json/encode "a\nb"))
    (t/eq "\"q\\\"q\"" (json/encode "q\"q"))
    (t/eq "\"\\\\\"" (json/encode "\\"))
    (t/eq "\"\\u0001\"" (json/encode "\x01"))
    (def cn "中文/🙂")
    (t/eq cn (json/decode (json/encode cn)))))

(t/test "decode scalars"
  (fn []
    (t/eq 1 (json/decode "1"))
    (t/eq -2.5 (json/decode "-2.5"))
    (t/eq 1e21 (json/decode "1e21"))
    (t/eq "x" (json/decode "\"x\""))
    (t/eq true (json/decode "true"))
    (t/eq false (json/decode "false"))
    (t/eq json/null (json/decode "null"))
    (t/eq "a\nb" (json/decode "\"a\\nb\""))
    (t/eq "中" (json/decode "\"\\u4e2d\""))
    (t/eq "🙂" (json/decode "\"\\ud83d\\ude42\""))))

(t/test "decode composites"
  (fn []
    (def v (json/decode "{\"a\":[1,{\"b\":null}],\"c\":\"d\"}"))
    (t/eq 1 (json/get-in v ["a" 0]))
    (t/eq json/null (json/get-in v ["a" 1 "b"]))
    (t/eq "d" (v "c"))))

(t/test "roundtrip nested"
  (fn []
    (def x {:model "m"
            :messages @[{:role "user" :content "hi 中文"}
                        {:role "assistant" :tool_calls @[{:id "c1"
                                                          :type "function"
                                                          :function {:name "read"
                                                                     :arguments "{\"path\":\"a\"}"}}]}
                        {:role "tool" :tool_call_id "c1" :content "ok"}]
            :temperature 0.2 :stream true :max_tokens 100})
    (def s1 (json/encode x))
    (t/eq s1 (json/encode (json/decode s1)))))

(t/test "rejects garbage"
  (fn []
    (t/raises (fn [] (json/decode "{")))
    (t/raises (fn [] (json/decode "[1,]")))
    (t/raises (fn [] (json/decode "{} x")))
    (t/raises (fn [] (json/decode "\"\\ud83d\"")))))

(t/test "pretty print parses back"
  (fn []
    (def x {:a @[1 2 {:b "c"}] :d true})
    (t/eq (json/decode (json/encode x)) (json/decode (json/encode-pretty x)))))

(t/test "decode-prefix"
  (fn []
    (def [v i] (json/decode-prefix "{\"a\":1}{\"b\":2}"))
    (t/eq 1 (v "a"))
    (def [v2 i2] (json/decode-prefix "{\"a\":1}{\"b\":2}" i))
    (t/eq 2 (v2 "b"))))

(t/run "json")
