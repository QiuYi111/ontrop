# line.janet -- a small line editor over a byte-key channel.
#
# Supports: UTF-8 aware cursor movement, history, inline ghost completion, and
# a transient completion menu drawn *below* the input line (cleared on submit,
# so the scrollback never keeps menu ghosts). It renders the whole editor from
# scratch on a single line, which keeps the implementation ~250 lines.

(import ./term :as term)
(import ./theme :as theme)
(import ./util :as u)

(var *writer* theme/out)
(defn set-writer! [f] (set *writer* f))
(defn- w [s] (*writer* s))

(defn- prev-boundary [s i]
  (var j (max 0 (dec i)))
  (while (and (> j 0) (<= 0x80 (in s j)) (< (in s j) 0xc0))
    (-- j))
  j)

(defn- next-boundary [s i]
  (def n (length s))
  (if (>= i n) n (let [[len _] (term/utf8-step s i)] (min n (+ i len)))))

(defn make [&opt opts]
  (def opts (or opts @{}))
  (def ed @{:buf "" :cur 0 :prompt (or (opts :prompt) (fn [] "> "))
            :complete (opts :complete) :menu nil :sel 0
            :picker nil :picker-sel 0 :picker-cb nil :picker-title nil
            :history @[] :hidx 0 :draft "" :silent (opts :silent)
            :max-menu 5})
  (when-let [h (opts :history)]
    (each line (u/lines (or (u/read-file h) ""))
      (when (> (length line) 0) (array/push (ed :history) line)))
    (set (ed :hidx) (length (ed :history))))
  ed)

(defn value [ed] (ed :buf))

(defn reset! [ed]
  (set (ed :buf) "")
  (set (ed :cur) 0)
  (set (ed :menu) nil)
  (set (ed :sel) 0)
  (set (ed :picker) nil)
  (set (ed :picker-sel) 0))

(defn set-picker!
  "Open a transient selector below the input line. items are
  {:label :summary :value}; cb receives the chosen item."
  [ed items cb &opt title]
  (set (ed :picker) (if (empty? items) nil items))
  (set (ed :picker-sel) 0)
  (set (ed :picker-cb) cb)
  (set (ed :picker-title) (or title "Select")))

(defn clear-picker! [ed]
  (set (ed :picker) nil)
  (set (ed :picker-sel) 0))

(defn- prompt-text [ed] ((ed :prompt)))

(defn- menu-entries [ed]
  (def c (ed :complete))
  (if (nil? c) @[] (or (c (ed :buf) (ed :cur)) @[])))

(defn- recompute-menu! [ed]
  (def entries (menu-entries ed))
  (set (ed :menu) (if (empty? entries) nil entries))
  (set (ed :sel) 0))

(defn- ghost-suffix [ed]
  (def m (ed :menu))
  (when (and (not (ed :picker)) m (= 1 (length m)))
    (def best ((first m) :insert))
    (def buf (ed :buf))
    (when (and best (> (length best) (length buf))
               (string/has-prefix? buf best))
      (string/slice best (length buf)))))

(defn- visible-window [ed avail]
  (def buf (ed :buf))
  (def cur (ed :cur))
  (def total (term/display-width buf))
  (if (<= total avail)
    {:text buf :pre "" :cursor (term/display-width (string/slice buf 0 cur))}
    (do
      (var start 0)
      (def target (+ avail -2))
      (while (and (< start cur)
                  (> (term/display-width (string/slice buf start cur)) target))
        (set start (next-boundary buf start)))
      (def pre-text (if (> start 0) "…" ""))
      {:text (string/slice buf start)
       :pre pre-text
       :cursor (term/display-width (string/slice buf start cur))})))

(defn render! [ed]
  (unless (ed :silent)
    (def width (term/width))
    (def p (term/cut-ansi (prompt-text ed) (max 10 (- width 16))))
    (def pw (term/display-width (term/strip-ansi p)))
    (def avail (max 8 (- width pw 2)))
    (def win (visible-window ed avail))
    (w "\r\x1b[J")
    (w p)
    (when (not (empty? (win :pre))) (w (theme/dim (win :pre))))
    (w (win :text))
    (when-let [g (ghost-suffix ed)]
      (def room (- avail (term/display-width (win :pre)) (term/display-width (win :text))))
      (when (> room 0)
        (w (theme/dim (term/cut-display g room)))))
    (def picker (ed :picker))
    (def menu (if picker picker (ed :menu)))
    (when (and menu (not (empty? menu)))
      (def shown (slice menu 0 (min (if picker 8 (ed :max-menu)) (length menu))))
      (def header (if picker (string "  " (theme/dim (or (ed :picker-title) "Select")) "  "
                                     (theme/dim "↑↓ · Enter · Esc")) ""))
      (when picker
        (w (theme/newline))
        (w (term/cut-ansi header (max 10 (- width 2)))))
      (var entry-index 0)
      (each entry shown
        (w (theme/newline))
        (def selected (= entry-index (if picker (ed :picker-sel) (ed :sel))))
        (++ entry-index)
        (def bullet (if selected (theme/accent "▸") " "))
        (def name (if selected (theme/accent (entry :label)) (theme/bold (entry :label))))
        (def summary (theme/dim (string "  " (or (entry :summary) ""))))
        (w (term/cut-ansi (string "  " bullet " " name summary)
                          (max 10 (- width 2)))))
      (w (string "\x1b[" (+ (length shown) (if picker 1 0)) "A")))
    (w "\r")
    (def col (+ pw (term/display-width (win :pre)) (win :cursor)))
    (when (> col 0) (w (string "\x1b[" col "C")))))

(defn- index-of [arr x]
  (var idx nil)
  (for i 0 (length arr)
    (when (= (arr i) x) (set idx i)))
  (or idx 0))

(defn erase! [ed]
  (unless (ed :silent) (w "\r\x1b[J")))

(defn- replace-token! [ed text]
  (def buf (ed :buf))
  (def cur (ed :cur))
  (var start cur)
  (while (and (> start 0)
              (let [b (in buf (dec start))]
                (not (or (= b 32) (= b 9)))))
    (set start (prev-boundary buf start)))
  (set (ed :buf) (string (string/slice buf 0 start) text (string/slice buf cur)))
  (set (ed :cur) (+ start (length text)))
  (recompute-menu! ed))

(defn- insert-text! [ed text]
  (def cur (ed :cur))
  (def buf (ed :buf))
  (set (ed :buf) (string (string/slice buf 0 cur) text (string/slice buf cur)))
  (set (ed :cur) (+ cur (length text)))
  (recompute-menu! ed))

(defn- history-step! [ed delta]
  (def hist (ed :history))
  (when (not (empty? hist))
    (when (= (ed :hidx) (length hist))
      (set (ed :draft) (ed :buf)))
    (var idx (+ (ed :hidx) delta))
    (set idx (max 0 (min (length hist) idx)))
    (set (ed :hidx) idx)
    (if (= idx (length hist))
      (set (ed :buf) (ed :draft))
      (set (ed :buf) (hist idx)))
    (set (ed :cur) (length (ed :buf)))
    (set (ed :menu) nil)))

(defn handle!
  "Apply one decoded key. Returns :submit, :eof, :cancel or nil."
  [ed key]
  (if (ed :picker)
    (do
      (def n (length (ed :picker)))
      (case key
        :up (set (ed :picker-sel) (mod (dec (ed :picker-sel)) n))
        :down (set (ed :picker-sel) (mod (inc (ed :picker-sel)) n))
        :shift-tab (set (ed :picker-sel) (mod (dec (ed :picker-sel)) n))
        :enter (do
                 (def item ((ed :picker) (ed :picker-sel)))
                 (set (ed :picker) nil)
                 (when-let [cb (ed :picker-cb)] (cb item)))
        :esc (set (ed :picker) nil)
        :ctrl-c (set (ed :picker) nil)
        nil)
      (render! ed)
      nil)
    (cond
    (= key :enter) :submit
    (= key :eof) :eof
    (= key :ctrl-c)
    (if (empty? (ed :buf))
      :cancel
      (do (reset! ed) (render! ed) nil))
    (= key :ctrl-d)
    (if (empty? (ed :buf)) :eof (do (set (ed :cur) (length (ed :buf))) nil))
    (= key :tab)
    (let [menu (ed :menu)]
      (if (and menu (not (empty? menu)))
        (do (replace-token! ed ((get menu (min (ed :sel) (dec (length menu)))) :insert))
            (set (ed :menu) nil))
        (do (recompute-menu! ed)
            (when-let [m (ed :menu)]
              (replace-token! ed ((first m) :insert))
              (set (ed :menu) nil)))))
    (= key :backspace)
    (when (> (ed :cur) 0)
      (def start (prev-boundary (ed :buf) (ed :cur)))
      (set (ed :buf) (string (string/slice (ed :buf) 0 start)
                             (string/slice (ed :buf) (ed :cur))))
      (set (ed :cur) start)
      (recompute-menu! ed))
    (= key :delete)
    (when (< (ed :cur) (length (ed :buf)))
      (def end (next-boundary (ed :buf) (ed :cur)))
      (set (ed :buf) (string (string/slice (ed :buf) 0 (ed :cur))
                             (string/slice (ed :buf) end)))
      (recompute-menu! ed))
    (= key :left) (when (> (ed :cur) 0) (set (ed :cur) (prev-boundary (ed :buf) (ed :cur))))
    (= key :right) (when (< (ed :cur) (length (ed :buf))) (set (ed :cur) (next-boundary (ed :buf) (ed :cur))))
    (= key :home) (set (ed :cur) 0)
    (= key :end) (set (ed :cur) (length (ed :buf)))
    (= key :ctrl-a) (set (ed :cur) 0)
    (= key :ctrl-e) (set (ed :cur) (length (ed :buf)))
    (= key :ctrl-u)
    (do
      (set (ed :buf) (string (string/slice (ed :buf) (ed :cur))))
      (set (ed :cur) 0)
      (recompute-menu! ed))
    (= key :ctrl-k)
    (do
      (set (ed :buf) (string (string/slice (ed :buf) 0 (ed :cur))))
      (recompute-menu! ed))
    (= key :ctrl-w)
    (do
      (def buf (ed :buf))
      (var start (ed :cur))
      (while (and (> start 0) (= 32 (in buf (dec start)))) (set start (prev-boundary buf start)))
      (while (and (> start 0) (not= 32 (in buf (dec start)))) (set start (prev-boundary buf start)))
      (set (ed :buf) (string (string/slice buf 0 start) (string/slice buf (ed :cur))))
      (set (ed :cur) start)
      (recompute-menu! ed))
    (= key :ctrl-l) (do (w "\x1b[2J\x1b[H") (render! ed) nil)
    (= key :up)
    (if (ed :menu)
      (do (set (ed :sel) (mod (dec (ed :sel)) (length (ed :menu)))) nil)
      (do (history-step! ed -1) nil))
    (= key :down)
    (if (ed :menu)
      (do (set (ed :sel) (mod (inc (ed :sel)) (length (ed :menu)))) nil)
      (do (history-step! ed 1) nil))
    (= key :esc) (do (set (ed :menu) nil) nil)
    (= key :shift-tab)
    (if (ed :menu)
      (do (set (ed :sel) (mod (dec (ed :sel)) (length (ed :menu)))) nil)
      nil)
    (and (string? key) (> (length key) 0)) (insert-text! ed key)
    nil)))

(defn submit!
  "Echo the accepted line into scrollback, reset the editor, return the text."
  [ed]
  (def text (ed :buf))
  (unless (ed :silent)
    (w "\r\x1b[J")
    (w (string (prompt-text ed)))
    (w text)
    (w (theme/newline)))
  (when (not (empty? text))
    (array/push (ed :history) text)
    (set (ed :hidx) (length (ed :history))))
  (reset! ed)
  text)

(defn save-history! [ed path]
  (when (> (length (ed :history)) 0)
    (u/write-file path (string (string/join (slice (ed :history) (max 0 (- (length (ed :history)) 500)))
                                            "\n") "\n"))))
