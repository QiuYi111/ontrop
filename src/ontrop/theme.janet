# theme.janet -- restrained terminal typography.
#
# Four levels of emphasis, semantic accents, and nothing else:
#   body      terminal default foreground (no escape at all)
#   muted     #6c7086  (thought, timing, metadata)
#   rail      #45475a  (borders, tree guides)
#   accent    #7aa2ff  (brand, tool names, links)
# plus green / red / amber / cyan for state. NO_COLOR, TERM=dumb and pipes
# degrade to plain text; nothing here writes when color is disabled.

(import ./util :as u)

(var *enabled* false)
(var *width* 100)

(defn init!
  "Configure output. ONTROP_COLOR=1 forces color on (useful when NO_COLOR is
  exported by the surrounding environment); ONTROP_COLOR=0/NO_COLOR/TERM=dumb
  disable it. :color false also disables."
  [&opt opts]
  (def opts (or opts @{}))
  (def force (os/getenv "ONTROP_COLOR"))
  (def env-nocolor (not (empty? (or (os/getenv "NO_COLOR") ""))))
  (def dumb? (= "dumb" (or (os/getenv "TERM") "")))
  (set *enabled*
       (cond
         (= force "1") true
         (= force "0") false
         (not (nil? force)) false
         env-nocolor false
         dumb? false
         :else (if (nil? (opts :color)) true (opts :color))))
  (when-let [w (opts :width)] (set *width* w))
  *enabled*)

(defn enabled? [] *enabled*)
(defn width [] *width*)

(defn- sgr [code s]
  (if *enabled* (string "\x1b[" code "m" s "\x1b[0m") (string s)))

(defn bold [s] (sgr "1" s))
(defn dim [s] (sgr "38;2;108;112;134" s))
(defn rail [s] (sgr "38;2;69;71;90" s))
(defn accent [s] (sgr "38;2;122;162;255" s))
(defn green [s] (sgr "38;2;78;209;126" s))
(defn red [s] (sgr "38;2;242;90;90" s))
(defn amber [s] (sgr "38;2;247;173;49" s))
(defn cyan [s] (sgr "38;2;125;207;255" s))
(defn purple [s] (sgr "38;2;187;154;247" s))

(defn out [s]
  (file/write stdout s)
  (file/flush stdout))

(defn newline []
  (if *enabled* "\r\n" "\n"))

(defn write [s] (out s))

(defn line [s]
  (out (string s (newline))))

(def spinner @["⠋" "⠙" "⠹" "⠸" "⠼" "⠴" "⠦" "⠧" "⠇" "⠏"])

(defn spinner-frame [i]
  (get spinner (mod i (length spinner))))

(defn human-tokens [n]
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

(defn one-line [s n]
  (u/one-line (string s) n))

# ---------------------------------------------------------------------------
# streaming markdown
#
# Tokens arrive in arbitrary chunks; we emit only complete lines. Six forms
# carry almost all assistant output: headings, bullets, blockquotes, fenced
# code, inline code and bold. The renderer is a small state machine, not a
# parser -- which is exactly the right size for a terminal.

(defn- inline [s]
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

(defn make-stream
  "Returns {:feed fn :flush fn :open? fn}. `sink` is a function receiving one
  already-formatted line (without newline)."
  [sink]
  (def st @{:pending "" :in-code false :lang nil :saw-code false})
  (defn emit-code [line]
    (sink (string (rail "│ ") (dim line))))
  (defn emit-line [line]
    (cond
      (string/has-prefix? "```" line)
      (if (st :in-code)
        (do (set (st :in-code) false) (sink (rail "╰─")))
        (do
          (set (st :in-code) true)
          (set (st :lang) (string/trim (string/slice line 3)))
          (sink (string (rail "╭─ ") (dim (if (empty? (st :lang)) "code" (st :lang)))))))
      (st :in-code) (emit-code line)
      (empty? (string/trim line)) (sink "")
      (string/has-prefix? "# " line) (sink (bold (string/slice line 2)))
      (string/has-prefix? "## " line) (sink (bold (string/slice line 3)))
      (string/has-prefix? "### " line) (sink (bold (string/slice line 4)))
      (string/has-prefix? "- " line) (sink (string (dim "• ") (inline (string/slice line 2))))
      (string/has-prefix? "* " line) (sink (string (dim "• ") (inline (string/slice line 2))))
      (string/has-prefix? "> " line) (sink (string (rail "│ ") (dim (inline (string/slice line 2)))))
      (string/has-prefix? "```" line) (sink (rail "╰─"))
      (sink (inline line))))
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

# ---------------------------------------------------------------------------
# prompt

(defn short-model [m]
  (def m (string m))
  (if (> (length m) 28) (string (string/slice m 0 27) "…") m))

(defn prompt-line
  "Informative prompt: brand, model, token budget, turn state."
  [ctx &opt opts]
  (def opts (or opts @{}))
  (def cfg (ctx :config))
  (def model (or (cfg :model) "?"))
  (def budget (or (cfg :context-budget) 96000))
  (def used (or (opts :tokens) 0))
  (def pct (if (> budget 0) (/ used budget) 0))
  (def usage (string (human-tokens used) "/" (human-tokens budget)))
  (def status (opts :status))
  (def bracket
    (string (dim "[")
            (if status
              (string (amber (string status)))
              (string (accent (short-model model))))
            (dim " · ")
            (if (>= pct 0.75) (amber usage) (dim usage))
            (dim "]")))
  (string (bold (green "ontrop")) " " bracket " " (accent "❯") " "))

