
(import ../../kernel/util :as u)
(import ../../kernel/core :as core)
(import ./driver :as driver)
(import ./theme :as theme)
(import ./picker :as picker)
(import ./paste :as paste)

(defn- prev-boundary [s i]
  (var j (max 0 (dec i)))
  (while (and (> j 0) (<= 0x80 (in s j)) (< (in s j) 0xc0))
    (-- j))
  j)

(defn- next-boundary [_ed s i]
  (def n (length s))
  (if (>= i n)
    n
    (do
      (def step (driver/utf8-step s i))
      (min n (+ i (step 0))))))

(defn make-editor [&opt opts]
  (def opts (or opts @{}))
  (def ed @{:buf "" :cur 0 :prompt (or (opts :prompt) (fn [] "> "))
            :complete (opts :complete) :menu nil :sel 0
            :history @[] :hidx 0 :draft "" :silent (opts :silent)
            :max-menu 5 :ctx (opts :ctx)})
  (when-let [hfile (opts :history)]
    (each line (u/lines (or (u/read-file hfile) ""))
      (when (> (length line) 0) (array/push (ed :history) line)))
    (set (ed :hidx) (length (ed :history))))
  ed)

(defn value [ed] (ed :buf))

(defn reset! [ed]
  (set (ed :buf) "")
  (set (ed :cur) 0)
  (set (ed :menu) nil)
  (set (ed :sel) 0))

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
  (def pk (when-let [c (ed :ctx)] (u/get-in c [:state :active-picker])))
  (when (and (not pk) m (= 1 (length m)))
    (def best ((first m) :insert))
    (def buf (ed :buf))
    (when (and best (> (length best) (length buf))
               (string/has-prefix? buf best))
      (string/slice best (length buf)))))

(defn- display-buf [s]
  (string/replace-all "\n" " ↵ " (string/replace-all "\r" "" s)))

# Map a raw buffer byte index to a byte index in display-buf. display-buf drops
# "\r" and turns each "\n" into " ↵ " (5 bytes), so raw offsets must not be
# used against the display string: they land mid-character.
(defn- display-index [raw upto]
  (var i 0)
  (var n 0)
  (while (< i upto)
    (def b (in raw i))
    (cond
      (= b 0x0d) nil
      (= b 0x0a) (+= n 5)
      (+= n 1))
    (++ i))
  n)

(defn visible-window [ed avail]
  (def raw (ed :buf))
  (def buf (display-buf raw))
  (def cur (min (length buf) (display-index raw (min (length raw) (ed :cur)))))
  # Bounding the measured span keeps this O(avail) instead of O(buffer). One
  # byte is at most one display column, so 4*avail bytes cover `avail` columns.
  (def tail-from (max 0 (- (length buf) (* 4 avail))))
  (def total (if (= tail-from 0)
               (driver/display-width buf)
               (+ avail 1 (driver/display-width (string/slice buf tail-from)))))
  (if (<= total avail)
    {:text buf :pre "" :cursor (driver/display-width (string/slice buf 0 cur))}
    (do
      # Walk backwards from the cursor once. The old version recomputed the whole
      # slice width on every step, which made render! O(n^2): 2400 chars took 1.2 s.
      (def target (+ avail -2))
      (var from cur)
      (var acc 0)
      (while (> from 0)
        (def prev (prev-boundary buf from))
        (def w (driver/char-width ((driver/utf8-step buf prev) 1)))
        (if (> (+ acc w) target)
          (break)
          (do (+= acc w) (set from prev))))
      # Cap the forward extent too: the old version sliced to the end of the
      # buffer, so a cursor at the head of a 200 KB buffer wrote 200 KB per keystroke.
      (var to cur)
      (var fwd 0)
      (def target-fwd (- avail 2 acc))
      (while (< to (length buf))
        (def step (driver/utf8-step buf to))
        (def w (driver/char-width (step 1)))
        (if (>= (+ fwd w) (max 1 target-fwd))
          (break)
          (do (+= fwd w) (set to (+ to (step 0))))))
      {:text (string (string/slice buf from to) (if (< to (length buf)) "…" ""))
       :pre (if (> from 0) "…" "")
       :cursor acc})))

(defn render! [ed]
  (unless (ed :silent)
    (def nl (theme/newline))
    (def enabled? (theme/enabled?))
    (def width (driver/width))

    (def p (driver/cut-ansi (prompt-text ed) (max 10 (- width 16)) enabled?))
    (def pw (driver/display-width (driver/strip-ansi p)))
    (def avail (max 8 (- width pw 2)))
    (def win (visible-window ed avail))
    (theme/out "\r\x1b[J")
    (theme/out p)
    (when (not (empty? (win :pre))) (theme/out (theme/dim (win :pre))))
    (theme/out (win :text))
    (when-let [g (ghost-suffix ed)]
      (def room (- avail (driver/display-width (win :pre)) (driver/display-width (win :text))))
      (when (> room 0)
        (theme/out (theme/dim (driver/cut-display g room)))))

    (def c (ed :ctx))
    (def pk (when c (u/get-in c [:state :active-picker])))
    (if pk
      (do
        (def lines (picker/render-lines c pk width))
        (each l lines
          (theme/out nl)
          (theme/out l))
        (theme/out (string "\x1b[" (length lines) "A")))
      (when-let [menu (ed :menu)]
        (when (not (empty? menu))
          (def shown (slice menu 0 (min (ed :max-menu) (length menu))))
          (var entry-index 0)
          (each entry shown
            (theme/out nl)
            (def selected (= entry-index (ed :sel)))
            (++ entry-index)
            (def bullet (if selected (theme/accent "▸") " "))
            (def name (if selected (theme/accent (entry :label)) (theme/bold (entry :label))))
            (def summary (theme/dim (string "  " (or (entry :summary) ""))))
            (theme/out (driver/cut-ansi (string "  " bullet " " name summary)
                                        (max 10 (- width 2))
                                        enabled?)))
          (theme/out (string "\x1b[" (length shown) "A")))))
    (theme/out "\r")
    (def col (+ pw (driver/display-width (win :pre)) (win :cursor)))
    (when (> col 0) (theme/out (string "\x1b[" col "C")))))

(defn erase! [ed]
  (unless (ed :silent)
    (theme/out "\r\x1b[J")))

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

(defn insert-text! [ed text]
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

(defn- collapse-paste
  "Long pastes become `@/abs/path`; short ones stay inline. A reference gets a
  trailing space so typing after a paste cannot corrupt the path."
  [s]
  (def out (paste/collapse (paste/normalize s)))
  (if (string/has-prefix? "@" out) (string out " ") out))

(defn handle! [ed key]
  (def c (ed :ctx))
  (def pk (when c (u/get-in c [:state :active-picker])))
  (if pk
    (do
      (def res (picker/handle-key! pk key))
      (when (= res :close)
        (put (c :state) :active-picker nil))
      (render! ed)
      nil)
    (do
      (var handled-custom nil)
      (when c
        (each kb (core/reg/list c :repl/keys)
          (when (and (nil? handled-custom) (= (kb :key) key))
            (def r ((kb :fn) ed c))
            (when r (set handled-custom r)))))
      (if handled-custom
        handled-custom
        (cond
          (and (dictionary? key) (key :paste))
          (do (insert-text! ed (collapse-paste (key :paste))) nil)
          (= key :cmd-v)
          (do (when-let [txt (driver/clipboard-paste)]
                (insert-text! ed (collapse-paste txt)))
              nil)
          (= key :cmd-c)
          (do (when (not (empty? (ed :buf)))
                (driver/clipboard-copy (ed :buf)))
              nil)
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
            (def end (next-boundary ed (ed :buf) (ed :cur)))
            (set (ed :buf) (string (string/slice (ed :buf) 0 (ed :cur))
                                   (string/slice (ed :buf) end)))
            (recompute-menu! ed))
          (= key :left) (when (> (ed :cur) 0) (set (ed :cur) (prev-boundary (ed :buf) (ed :cur))))
          (= key :right) (when (< (ed :cur) (length (ed :buf))) (set (ed :cur) (next-boundary ed (ed :buf) (ed :cur))))
          (= key :home) (set (ed :cur) 0)
          (= key :end) (set (ed :cur) (length (ed :buf)))
          (= key :ctrl-a) (set (ed :cur) 0)
          (= key :ctrl-e) (set (ed :cur) (length (ed :buf)))
          (= key :ctrl-u)
          (do (set (ed :buf) (string (string/slice (ed :buf) (ed :cur))))
              (set (ed :cur) 0)
              (recompute-menu! ed))
          (= key :ctrl-k)
          (do (set (ed :buf) (string (string/slice (ed :buf) 0 (ed :cur))))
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
          (= key :ctrl-l)
          (do
            (theme/out "\x1b[2J\x1b[H")
            (render! ed)
            nil)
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
          nil)))))

(defn submit! [ed]
  (def text (ed :buf))
  (unless (ed :silent)
    (theme/out "\r\x1b[J")
    (theme/out (string (prompt-text ed)))
    (theme/out (display-buf text))
    (theme/out (theme/newline)))
  (when (not (empty? text))
    (array/push (ed :history) text)
    (set (ed :hidx) (length (ed :history))))
  (reset! ed)
  text)

(defn save-history! [ed path]
  (when (> (length (ed :history)) 0)
    (u/write-file path (string (string/join (slice (ed :history) (max 0 (- (length (ed :history)) 500)))
                                            "\n") "\n"))))

(defn init! [_ctx] nil)
