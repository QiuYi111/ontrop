
(import ../../kernel/util :as u)
(import ../../kernel/core :as core)
(import ./theme :as theme)
(import ./driver :as driver)
(import ./editor :as editor)

(defn- rel-path [p]
  (def cwd (string (os/cwd) "/"))
  (def p (string p))
  (if (string/has-prefix? cwd p) (string/slice p (length cwd)) p))

(defn- strip-cd [cmd]
  (def prefix (string "cd " (u/sh-quote (os/cwd)) " && "))
  (def cmd (string cmd))
  (if (string/has-prefix? prefix cmd) (string/slice cmd (length prefix)) cmd))

(defn- read-total [content]
  (def line (first (u/lines content)))
  (def i (string/find " of " line))
  (if i (scan-number (string/slice line (+ i 4))) nil))

(defn- bash-exit [content]
  (var code nil)
  (each l (u/lines content)
    (when (string/has-prefix? "exit: " l)
      (set code (scan-number (string/slice l 6)))))
  code)

(defn- plural [n word] (string n " " word (if (= n 1) "" "s")))
(defn- first-n [arr n] (slice arr 0 (min n (length arr))))
(defn- last-n [arr n] (slice arr (max 0 (- (length arr) n)) (length arr)))

(defn- body-lines [content]
  (def ls (filter |(not (string/has-prefix? "exit: " $)) (u/lines content)))
  (while (and (not (empty? ls)) (empty? (string/trim (last ls))))
    (array/pop ls))
  ls)

(defn- tool-target [name args]
  (def a (or args @{}))
  (case name
    "read" (rel-path (or (a :path) ""))
    "write" (rel-path (or (a :path) ""))
    "edit" (rel-path (or (a :path) ""))
    "grep" (string "\"" (or (a :pattern) "") "\"")
    "bash" (strip-cd (or (a :command) ""))
    "eval" (u/one-line (or (a :code) "") 60)
    (u/one-line (string/format "%j" a) 60)))

(defn- tool-report [name args content is-err]
  (def a (or args @{}))
  (def red theme/red)
  (def green theme/green)
  (def dim theme/dim)
  (case name
    "read" (if is-err
             {:meta (u/one-line content 60) :bad true :preview @[] :folded 0}
             {:meta (plural (or (read-total content) (length (u/lines content))) "line")
              :bad false :preview @[] :folded 0})
    "write" {:meta (if is-err (u/one-line content 60) "written") :bad is-err :preview @[] :folded 0}
    "edit"
    (do
      (def old-lines (u/lines (string (or (a :old) ""))))
      (def new-lines (u/lines (string (or (a :new) ""))))
      (def diff (array/concat
                 (map |(red (string "- " $)) (first-n old-lines 6))
                 (map |(green (string "+ " $)) (first-n new-lines 6))))
      {:meta (string (green (string "+" (length new-lines))) " "
                     (red (string "-" (length old-lines))))
       :bad is-err :preview (if is-err @[] diff)
       :folded (if is-err 0 (+ (length old-lines) (length new-lines)))})
    "bash"
    (do
      (def code (bash-exit content))
      (def body (body-lines content))
      (if (or is-err (and (number? code) (not= 0 code)))
        {:meta (string "exit " (or code "?")) :bad true :preview (map |(red $) (last-n body 8)) :folded 0}
        {:meta (if (empty? body) "ok" (plural (length body) "line"))
         :bad false
         :preview (if (and (not (empty? body)) (<= (length body) 8))
                    (map |(dim (string/trim $)) (first-n body 2))
                    @[])
         :folded (if (> (length body) 2) (- (length body) 2) 0)}))
    "grep"
    (if (or is-err (string/find "no matches" content))
      {:meta (if is-err (u/one-line content 60) "no matches") :bad is-err :preview @[] :folded 0}
      (do
        (def hits (length (filter |(not (empty? (string/trim $))) (u/lines content))))
        {:meta (plural hits "hit") :bad false
         :preview (map |(dim (string/trim $)) (first-n (u/lines content) 2))
         :folded (max 0 (- hits 2))}))
    "eval"
    {:meta (if is-err "" "ok") :bad is-err
     :preview (if (empty? (string/trim content)) @[]
                (map |(dim (string/trim $)) (first-n (u/lines content) 2)))
     :folded (max 0 (- (length (u/lines content)) 2))}
    {:meta "" :bad is-err
     :preview (if (empty? (string/trim content)) @[] @[(dim (u/one-line content 120))])
     :folded 0}))

(defn- mutable
  "Tool-output items are mutable tables. A restored or hand-built state may
  hand back an immutable struct, and `put` on a struct raises
  `expected array, table or buffer, got <struct ...>`; copy it instead."
  [x]
  (if (struct? x) (struct/to-table x) x))

(defn- outputs!
  "The live, mutable `:outputs` array of `s`. Entries that arrive as structs
  (restored image, hand-built state, or a caller that skipped `@{}`) are
  replaced in place, so every later `put` works and the toggle state sticks."
  [s]
  (if (struct? s)
    # Cannot persist into an immutable struct; hand back a mutable copy so
    # rendering and toggling still work instead of panicking.
    (let [a @[]]
      (each item (or (s :outputs) @[]) (array/push a (mutable item)))
      a)
    (do
      (def outs (or (s :outputs)
                    (let [a @[]] (put s :outputs a) a)))
      (for i 0 (length outs)
        (when (struct? (outs i))
          (put outs i (struct/to-table (outs i)))))
      outs)))

(defn- find-output [s id]
  (var found nil)
  (each item (outputs! s)
    (when (= id (item :id)) (set found item)))
  found)

(defn- output-lines
  "Lines for one tool result: the full body when `:expanded`, else preview plus
  the fold hint. Both directions go through here, so Ctrl+O is a real toggle."
  [item width]
  (def item (mutable item))
  (def content (string (or (item :content) "")))
  (def out @[])
  (def inner (max 20 (- width 8)))
  (if (item :expanded)
    (do
      (def all-ls (if (empty? (string/trim content)) @[] (u/lines content)))
      (def max-v 200)
      (each l (first-n all-ls max-v)
        (array/push out (string "  " (theme/rail "│ ")
                                (driver/cut-ansi (theme/dim l) inner (theme/enabled?)))))
      (when (> (length all-ls) max-v)
        (array/push out (string "  " (theme/rail "│ ")
                                (theme/dim (string "… +" (- (length all-ls) max-v)
                                                   " lines (/expand " (item :id) ")"))))))
    (do
      (each pv (or (item :preview) @[])
        (array/push out (string "  " (theme/rail "│ ")
                                (driver/cut-ansi pv inner (theme/enabled?)))))
      (when (> (or (item :folded) 0) 0)
        (array/push out (string "  " (theme/rail "│ ")
                                (theme/dim (string "… +" (item :folded)
                                                   " lines (Ctrl+O or /expand "
                                                   (item :id) ")")))))))
  out)

(defn init! [ctx]
  (def md @{:stream nil})
  (put (ctx :state) :repl/md md)
  (put (ctx :state) :repl/verbose-tools false)
  (core/on-dispose! (fn []
                      (put (ctx :state) :repl/md nil)
                      (put (ctx :state) :repl/verbose-tools nil)))

  (defn st [] (u/get-in ctx [:state :repl/state]))
  (defn ed [] (when-let [s (st)] (s :ed)))

  (defn erase-ed []
    (when (ed) (editor/erase! (ed))))
  (defn render-ed []
    (when (ed) (editor/render! (ed))))

  (defn ensure-md []
    (or (md :stream)
        (let [s (theme/make-stream (fn [l] (theme/write (string l (theme/newline)))))]
          (put md :stream s)
          s)))
  (defn end-md []
    (when-let [s (md :stream)]
      ((s :flush))
      (put md :stream nil)))
  (defn print-line! [s]
    (erase-ed)
    (theme/line s)
    (render-ed))
  (defn emit-lines! [lines]
    (erase-ed)
    (each l lines (theme/write (string l (theme/newline))))
    (render-ed))

  (core/handle ctx :ui/delta
               (fn [p _ c]
                 (when-let [s (st)]
                   (put s :streaming true)
                   (when (s :status) (put s :status nil)))
                 (erase-ed)
                 (((ensure-md) :feed) (p :text))
                 (render-ed)))

  (core/handle ctx :ui/status
               (fn [p _ c]
                 (when-let [s (st)]
                   (put s :status (p :status))
                   (when (p :status) (render-ed)))))

  (core/handle ctx :ui/thinking
               (fn [p _ c]
                 (when-let [s (st)]
                   (def n (+ (or (s :think-chars) 0) (length (or (p :text) ""))))
                   (put s :think-chars n)
                   (def tok (math/ceil (/ n 3.6)))
                   (put s :status (string "thinking · " (theme/human-tokens tok)))
                   (render-ed))))

  (core/handle ctx :ui/end-stream
               (fn [_ _ c]
                 (when-let [s (st)]
                   (put s :streaming false)
                   (put s :think-chars 0))
                 (erase-ed)
                 (end-md)
                 (render-ed)))

  (core/handle ctx :ui/tool-start
               (fn [p _ c]
                 (erase-ed)
                 (end-md)
                 (render-ed)
                 (when-let [s (st)]
                   (def name (p :name))
                   (def args (p :arguments))
                   (put s :streaming false)
                   (put s :think-chars 0)
                   (put s :tool-t0 (os/clock :monotonic))
                   (put s :tool-name name)
                   (put s :tool-target (tool-target name args))
                   (put s :tool-args args)
                   (put s :status (string name " " (u/one-line (tool-target name args) 40))))
                 (render-ed)))

  (core/handle ctx :ui/tool-end
               (fn [p _ c]
                 (when-let [s (st)]
                   (put s :status nil)
                   (def started (or (s :tool-t0) (os/clock :monotonic)))
                   (def ms (math/round (* 1000 (- (os/clock :monotonic) started))))
                   (def name (p :name))
                   (def result (p :result))
                   (def is-err (result :is-error))
                   (def content (string (or (result :content) "")))
                   (def id (inc (or (s :output-id) 0)))
                   (put s :output-id id)
                   (def verbose? (u/get-in c [:state :repl/verbose-tools]))
                   (def report (tool-report name (s :tool-args) content is-err))
                   (def item @{:id id :name name :content content :args (s :tool-args)
                               :preview (report :preview)
                               :folded (report :folded)
                               :expanded (if verbose? true false)})
                   (def outs (outputs! s))
                   (array/push outs item)
                   (when (> (length outs) 30) (array/remove outs 0 1))
                   (def width (max 40 (driver/width)))
                   (def glyph (if (report :bad) (theme/red "✗") (theme/green "✓")))
                   (def verb (theme/bold (theme/cyan (string/format "%-6s" name))))
                   (def target (driver/cut-ansi (theme/dim (or (s :tool-target) ""))
                                                (max 12 (- width 10 (length (report :meta)) 10))
                                                (theme/enabled?)))
                   (def meta (if (report :bad) (theme/red (report :meta)) (theme/dim (report :meta))))
                   (def block @[""])
                   (array/push block
                               (string "  " glyph " " verb " " target
                                       (if (empty? (report :meta)) "" (string "  " meta))
                                       " " (theme/rail "·") " "
                                       (theme/dim (if (< ms 1) "<1ms" (string ms "ms")))))
                   (array/concat block (output-lines item width))
                   (emit-lines! block))))

  (core/reg/add! ctx :repl/keys
                 {:key :ctrl-o
                  :name :toggle-expand
                  :fn (fn [ed-arg c]
                        # Toggle the last shown tool result both ways, then say
                        # which direction the next Ctrl+O will go. Every write is
                        # protected: a key handler that throws kills the read
                        # loop, and the loop only stops after the in-flight turn.
                        (def width (max 40 (driver/width)))
                        (def res
                          (protect
                           (do
                             (when ed-arg (editor/erase! ed-arg))
                             (def s (st))
                             (def item (when s
                                         (def outs (outputs! s))
                                         (when (not (empty? outs)) (last outs))))
                             (if item
                               (do
                                 (put item :expanded (not (item :expanded)))
                                 (put (c :state) :repl/verbose-tools (item :expanded))
                                 (theme/write (string (theme/dim (string "  [" (item :name)
                                                                          " #" (item :id) "]"))
                                                      (theme/newline)))
                                 (each l (output-lines item width)
                                   (theme/write (string l (theme/newline)))))
                               (do
                                 (def next-v (not (u/get-in c [:state :repl/verbose-tools])))
                                 (put (c :state) :repl/verbose-tools next-v)))
                             (theme/line (theme/dim
                                          (if (u/get-in c [:state :repl/verbose-tools])
                                            "· tool output expanded (Ctrl+O to fold)"
                                            "· tool output folded (Ctrl+O to expand)")))
                             (when ed-arg (editor/render! ed-arg))
                             :handled)))
                        (if (res 0)
                          (res 1)
                          (do
                            (theme/line (theme/red (string "! Ctrl+O: " (res 1))))
                            (when ed-arg (editor/render! ed-arg))
                            :handled)))}
                 :toggle-expand)

  (core/handle ctx :ui/info (fn [p _ c] (print-line! (theme/dim (string "· " (or (p :message) (p :msg) ""))))))
  (core/handle ctx :ui/warn (fn [p _ c] (print-line! (theme/amber (string "! " (or (p :message) (p :msg) ""))))))
  (core/handle ctx :ui/error (fn [p _ c] (print-line! (theme/red (string "! " (or (p :message) (p :msg) ""))))))
  (core/handle ctx :ui/banner
               (fn [p _ c]
                 (print-line! (string (theme/bold (theme/green "ontrop"))
                                      (theme/dim " · Janet-native self-evolving agent")))
                 (print-line! (theme/dim "  /help 命令   ,expr 求值   !shell   @补全   ^O 展开"))))
  nil)
