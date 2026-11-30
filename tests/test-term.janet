(import ./harness :as t)
(import ../src/ontrop/term :as term)
(import ../src/ontrop/util :as u)

(t/test "display width counts CJK and emoji as two cells"
  (fn []
    (t/eq 3 (term/display-width "abc"))
    (t/eq 4 (term/display-width "中文"))
    (t/eq 6 (term/display-width "a中b文"))
    (t/eq 2 (term/display-width "🙂"))
    (t/eq 0 (term/display-width ""))))

(t/test "utf8-cut never splits a code point"
  (fn []
    (t/eq "" (u/utf8-cut "中文" 1))
    (t/eq "中" (u/utf8-cut "中文" 3))
    (t/eq "中" (u/utf8-cut "中文" 4))
    (t/eq "中文" (u/utf8-cut "中文" 99))))

(t/test "cut-display respects display cells"
  (fn []
    (t/eq "中" (term/cut-display "中文abc" 2))
    (t/eq "中文" (term/cut-display "中文abc" 4))
    (t/eq "中文a" (term/cut-display "中文abc" 5))
    (t/eq "" (term/cut-display "中" 1))))

(t/test "strip-ansi removes CSI sequences"
  (fn []
    (t/eq "red" (term/strip-ansi "\x1b[31mred\x1b[0m"))
    (t/eq "ab" (term/strip-ansi "a\x1b[2Kb"))))

(t/test "decoder handles text, control keys and escape sequences"
  (fn []
    (def d (term/make-decoder))
    (t/eq @["h" "i" :enter] (d "hi\r"))
    (t/eq @[:backspace :tab :ctrl-c :ctrl-d] (d "\x7f\t\x03\x04"))
    (t/eq @[:up :down :right :left] (d "\x1b[A\x1b[B\x1b[C\x1b[D"))
    (t/eq @[:delete :home :end] (d "\x1b[3~\x1b[H\x1b[F"))
    (t/eq @[:esc] (d "\x1b"))))

(t/run "term")
