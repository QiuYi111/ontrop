# plugins/repl/picker.janet -- filterable, scrollable interactive picker (:ui/pick).
#
# Zero cross-plugin imports: resolves :repl/theme and :repl/driver dynamically
# so hot-swapping either immediately changes picker rendering.

(import ../../kernel/core :as core)
(import ./theme :as theme)
(import ./driver :as driver)

(setdyn :ontrop/ns "picker")

(defn make-picker [items cb &opt title]
  @{:items items
    :filter ""
    :sel 0
    :offset 0
    :max-rows 8
    :cb cb
    :title (or title "Select")})

(defn filtered-items [pk]
  (def q (string/ascii-lower (or (pk :filter) "")))
  (if (empty? q)
    (pk :items)
    (filter (fn [it]
              (or (string/find q (string/ascii-lower (or (it :label) "")))
                  (string/find q (string/ascii-lower (or (it :summary) "")))))
            (pk :items))))

(defn handle-key! [pk key]
  (def vis (filtered-items pk))
  (def n (length vis))
  (cond
    (or (= key :esc) (= key :ctrl-c)) :close
    (= key :enter)
    (do
      (when (> n 0)
        (def idx (min (pk :sel) (dec n)))
        (when-let [cb (pk :cb)] (cb (vis idx))))
      :close)
    (or (= key :up) (= key :shift-tab))
    (when (> n 0)
      (def next-sel (mod (dec (pk :sel)) n))
      (put pk :sel next-sel)
      (when (< next-sel (pk :offset)) (put pk :offset next-sel))
      (when (>= next-sel (+ (pk :offset) (pk :max-rows)))
        (put pk :offset (max 0 (- next-sel (dec (pk :max-rows))))))
      :redraw)
    (= key :down)
    (when (> n 0)
      (def next-sel (mod (inc (pk :sel)) n))
      (put pk :sel next-sel)
      (when (< next-sel (pk :offset)) (put pk :offset next-sel))
      (when (>= next-sel (+ (pk :offset) (pk :max-rows)))
        (put pk :offset (max 0 (- next-sel (dec (pk :max-rows))))))
      :redraw)
    (= key :backspace)
    (do
      (def f (or (pk :filter) ""))
      (when (> (length f) 0)
        (put pk :filter (string/slice f 0 (dec (length f))))
        (put pk :sel 0)
        (put pk :offset 0))
      :redraw)
    (and (string? key) (> (length key) 0))
    (do
      (put pk :filter (string (or (pk :filter) "") key))
      (put pk :sel 0)
      (put pk :offset 0)
      :redraw)
    :redraw))

(core/defun render-lines [ctx pk width]
  (def dim theme/dim)
  (def accent theme/accent)
  (def bold theme/bold)
  (def enabled? (theme/enabled?))
  (def cut-ansi driver/cut-ansi)

  (def vis (filtered-items pk))
  (def total (length vis))
  (def maxr (pk :max-rows))
  (def off (min (pk :offset) (max 0 (- total maxr))))
  (def shown (slice vis off (min total (+ off maxr))))
  (def range-str (if (> total maxr)
                   (string "  " (inc off) "-" (+ off (length shown)) "/" total)
                   (string "  " total)))
  (def f (or (pk :filter) ""))
  (def header
    (string "  " (dim (or (pk :title) "Select"))
            (dim range-str)
            (if (empty? f)
              (dim "  ↑↓ · type to filter · Enter · Esc")
              (string "  filter: " (accent f)))))
  (def lines @[header])
  (if (empty? shown)
    (array/push lines (dim "    (no matches)"))
    (do
      (var idx off)
      (each entry shown
        (def selected (= idx (pk :sel)))
        (++ idx)
        (def bullet (if selected (accent "▸") " "))
        (def name (if selected (accent (entry :label)) (bold (entry :label))))
        (def summary (dim (string "  " (or (entry :summary) ""))))
        (array/push lines (cut-ansi (string "  " bullet " " name summary)
                                    (max 10 (- width 2))
                                    enabled?)))))
  lines)

(defn init! [ctx]
  (core/handle ctx :ui/pick
               (fn [payload next ctx]
                 (def pk (make-picker (payload :items) (payload :on-select) (payload :title)))
                 (put (ctx :state) :active-picker pk)
                 pk))
  nil)
