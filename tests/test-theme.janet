(import ./harness :as t)
(import ../src/ontrop/theme :as theme)

(t/test "human tokens and durations"
  (fn []
    (t/eq "999" (theme/human-tokens 999))
    (t/eq "1.2k" (theme/human-tokens 1234))
    (t/eq "10k" (theme/human-tokens 10000))
    (t/eq "12ms" (theme/human-ms 12))
    (t/eq "1.5s" (theme/human-ms 1500))
    (t/eq "2.0m" (theme/human-ms 120000))))

(t/test "markdown stream renders headings, lists, code rails"
  (fn []
    (def lines @[])
    (def s (theme/make-stream (fn [l] (array/push lines l))))
    ((s :feed) "## 标题\n\n- 第一项 **粗** 和 `code`\n```janet\n(def x 1)\n```\n")
    ((s :flush))
    (t/eq "标题" (lines 0))
    (t/eq "" (lines 1))
    (t/ok (string/find "• " (lines 2)))
    (t/ok (string/find "粗" (lines 2)))
    (t/ok (string/find "code" (lines 2)))
    (t/ok (string/find "janet" (lines 3)))
    (t/ok (string/find "(def x 1)" (lines 4)))
    (t/ok (string/find "╰" (lines 5)))))

(t/test "markdown stream buffers partial lines"
  (fn []
    (def lines @[])
    (def s (theme/make-stream (fn [l] (array/push lines l))))
    ((s :feed) "hello ")
    (t/eq 0 (length lines))
    ((s :feed) "world\nnext")
    (t/eq @["hello world"] lines)
    ((s :flush))
    (t/eq @["hello world" "next"] lines)))

(t/test "prompt is informative and degrades without color"
  (fn []
    (theme/init! {:color false})
    (def ctx @{:config @{:model "m" :context-budget 100000}})
    (def p (theme/prompt-line ctx {:tokens 50000}))
    (t/ok (string/find "ontrop" p))
    (t/ok (string/find "50k/100k" p))
    (t/ok (string/find "❯" p))
    (t/not-ok (string/find "\x1b[" p))))

(t/run "theme")
