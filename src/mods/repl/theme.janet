# mods/repl/theme.janet -- terminal typography, palette, and streaming markdown parser.

(import ../../kernel/core :as core)

(setdyn :ontrop/ns "theme")

(def spinner @["⠋" "⠙" "⠹" "⠸" "⠼" "⠴" "⠦" "⠧" "⠇" "⠏"])

(defn spinner-frame [i]
  (get spinner (mod i (length spinner))))

(core/defun human-tokens [n]
  (def n (or n 0))
  (cond
    (< n 1000) (string n)
    (< n 10000) (string/format "%.1fk" (/ n 1000))
    (string/format "%.0fk" (/ n 1000))))

(defn human-ms [ms]
  (def ms (math/round ms))
  (cond
    (< ms 1000) (string ms "ms")
    (< ms 60000) (string/format "%.1fs" (/ ms 1000))
    (string/format "%.1fm" (/ ms 60000))))

(defn short-model [m]
  (def m (string m))
  (if (> (length m) 28) (string (string/slice m 0 27) "…") m))

(defn out [s]
  (file/write stdout s)
  (file/flush stdout))

(def- ts @{:enabled false})

(defn enabled? [] (ts :enabled))

(defn- sgr [code s]
  (if (ts :enabled) (string "\x1b[" code "m" s "\x1b[0m") (string s)))

(core/defun bold [s] (sgr "1" s))
(core/defun dim [s] (sgr "38;2;108;112;134" s))
(core/defun rail [s] (sgr "38;2;69;71;90" s))
(core/defun accent [s] (sgr "38;2;122;162;255" s))
(core/defun green [s] (sgr "38;2;78;209;126" s))
(core/defun red [s] (sgr "38;2;242;90;90" s))
(core/defun amber [s] (sgr "38;2;247;173;49" s))
(core/defun cyan [s] (sgr "38;2;125;207;255" s))
(core/defun purple [s] (sgr "38;2;187;154;247" s))

(defn newline [] (if (ts :enabled) "\r\n" "\n"))
(core/defun write [s] (out s))
(core/defun line [s] (out (string s (newline))))

(defn setup-color! [&opt opts]
  (def opts (or opts @{}))
  (def force (os/getenv "ONTROP_COLOR"))
  (def env-nocolor (not (empty? (or (os/getenv "NO_COLOR") ""))))
  (def dumb? (= "dumb" (or (os/getenv "TERM") "")))
  (put ts :enabled
       (cond
         (= force "1") true
         (= force "0") false
         (not (nil? force)) false
         env-nocolor false
         dumb? false
         :else (if (nil? (opts :color)) true (opts :color))))
  (ts :enabled))

(defn inline [s]
  (def buf (buffer/new (length s)))
  (var i 0)
  (def n (length s))
  (while (< i n)
    (def b (in s i))
    (cond
      (and (= b 96) (< i (dec n)))
      (do
        (def j (string/find "`" s (inc i)))
        (if j
          (do (buffer/push-string buf (cyan (string/slice s (inc i) j))) (set i (inc j)))
          (do (buffer/push-byte buf b) (++ i))))
      (and (= b 42) (< (+ i 1) n) (= 42 (in s (inc i))))
      (do
        (def j (string/find "**" s (+ i 2)))
        (if j
          (do (buffer/push-string buf (bold (string/slice s (+ i 2) j))) (set i (+ j 2)))
          (do (buffer/push-byte buf b) (++ i))))
      (do (buffer/push-byte buf b) (++ i))))
  (string buf))

(defn make-stream [sink]
  (def st @{:pending "" :in-code false :lang nil})
  (defn emit-code [l] (sink (string (rail "│ ") (dim l))))
  (defn emit-line [l]
    (cond
      (string/has-prefix? "```" l)
      (if (st :in-code)
        (do (set (st :in-code) false) (sink (rail "╰─")))
        (do
          (set (st :in-code) true)
          (set (st :lang) (string/trim (string/slice l 3)))
          (sink (string (rail "╭─ ") (dim (if (empty? (st :lang)) "code" (st :lang)))))))
      (st :in-code) (emit-code l)
      (empty? (string/trim l)) (sink "")
      (string/has-prefix? "# " l) (sink (bold (string/slice l 2)))
      (string/has-prefix? "## " l) (sink (bold (string/slice l 3)))
      (string/has-prefix? "### " l) (sink (bold (string/slice l 4)))
      (string/has-prefix? "- " l) (sink (string (dim "• ") (inline (string/slice l 2))))
      (string/has-prefix? "* " l) (sink (string (dim "• ") (inline (string/slice l 2))))
      (string/has-prefix? "> " l) (sink (string (rail "│ ") (dim (inline (string/slice l 2)))))
      (sink (inline l))))
  (defn feed [text]
    (set (st :pending) (string (st :pending) (or text "")))
    (var go true)
    (while go
      (def nl (string/find "\n" (st :pending)))
      (if (nil? nl)
        (set go false)
        (do
          (def line* (string/slice (st :pending) 0 nl))
          (set (st :pending) (string/slice (st :pending) (inc nl)))
          (emit-line line*)))))
  (defn flush []
    (when (> (length (st :pending)) 0)
      (emit-line (st :pending))
      (set (st :pending) ""))
    (when (st :in-code)
      (set (st :in-code) false)
      (sink (rail "╰─"))))
  @{:feed feed :flush flush :in-code? (fn [] (st :in-code))})

(defn init! [ctx]
  (put (ctx :state) :repl/theme-state ts)
  (core/on-dispose! (fn []
                      (put ts :enabled false)
                      (put (ctx :state) :repl/theme-state nil)))
  nil)
