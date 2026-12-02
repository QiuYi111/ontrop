# mods/repl/markdown.janet -- stateless streaming markdown & tool-card renderer.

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
                   (array/push (s :outputs) {:id id :name name :content content :args (s :tool-args)
                                             :folded (> (report :folded) 0)
                                             :expanded (if verbose? true false)})
                   (when (> (length (s :outputs)) 30) (array/remove (s :outputs) 0 1))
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
                   (if verbose?
                     (let [all-ls (if (empty? (string/trim content)) @[] (u/lines content))
                           max-v 120
                           shown-ls (first-n all-ls max-v)
                           rem (max 0 (- (length all-ls) max-v))]
                       (each l shown-ls
                         (array/push block (string "  " (theme/rail "│ ")
                                                   (driver/cut-ansi (theme/dim l) (max 20 (- width 8)) (theme/enabled?)))))
                       (when (> rem 0)
                         (array/push block
                                     (string "  " (theme/rail "│ ")
                                             (theme/dim (string "… +" rem " lines (/expand " id ")"))))))
                     (do
                       (each pv (report :preview)
                         (array/push block (string "  " (theme/rail "│ ")
                                                   (driver/cut-ansi pv (max 20 (- width 8)) (theme/enabled?)))))
                       (when (> (report :folded) 0)
                         (array/push block
                                     (string "  " (theme/rail "│ ")
                                             (theme/dim (string "… +" (report :folded) " lines (Ctrl+O or /expand " id ")")))))))
                   (emit-lines! block))))

  (core/reg/add! ctx :repl/keys
                 {:key :ctrl-o
                  :name :toggle-expand
                  :fn (fn [ed-arg c]
                        (def next-v (not (u/get-in c [:state :repl/verbose-tools])))
                        (put (c :state) :repl/verbose-tools next-v)
                        (when ed-arg (editor/erase! ed-arg))
                        (if next-v
                          (do
                            (when-let [s (st)
                                       outs (s :outputs)
                                       item (when (not (empty? outs)) (last outs))]
                              (when (not (item :expanded))
                                (put item :expanded true)
                                (def width (max 40 (driver/width)))
                                (theme/write (string (theme/dim (string "  [" (item :name) " #" (item :id) "]")) (theme/newline)))
                                (each l (first-n (u/lines (item :content)) 200)
                                  (theme/write (string "  " (theme/rail "│ ")
                                                       (driver/cut-ansi (theme/dim l) (max 20 (- width 8)) (theme/enabled?))
                                                       (theme/newline))))))
                            (theme/line (theme/dim "· verbose tool output on (Ctrl+O to fold)")))
                          (theme/line (theme/dim "· verbose tool output off (Ctrl+O to expand)")))
                        :handled)}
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
