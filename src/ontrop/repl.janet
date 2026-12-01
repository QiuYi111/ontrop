# repl.janet -- the streaming, plugin-driven REPL.
#
# The prompt is the only transient surface: output is written above it and the
# prompt is repainted beneath, so scrollback, selection and pipes all keep
# working. Input is a byte stream from `cat`; line.janet turns it into editing,
# history, ghost completion and a transient slash menu. While a turn runs the
# same input line queues steering messages -- no thread is killed, no mode is
# switched.

(import ./agent :as agent)
(import ./theme :as theme)
(import ./term :as term)
(import ./paths :as paths)
(import ./line :as line)
(import ./live :as live)
(import ./harness :as h)
(import ./session :as session)
(import ./context :as context)
(import ./snapshot :as snap)
(import ./util :as u)

(var *state* nil)

(defn- ctx [] (*state* :ctx))
(defn- ed [] (*state* :ed))

(defn- refresh! [st]
  (def sess ((ctx) :session))
  (def msgs (session/messages sess))
  (put st :tokens (+ (u/token-estimate (context/system-prompt (ctx)))
                     (context/estimate msgs))))

(defn- prompt-fn []
  (def st *state*)
  (def busy? (st :busy))
  (theme/prompt-line (ctx)
                     {:tokens (st :tokens)
                      :status (when (and busy? (not (st :streaming)))
                                (string (theme/spinner-frame (st :frame))
                                        " " (or (st :status) "working")))}))

(defn- print-line! [st s]
  (line/erase! (ed))
  (theme/line s)
  (line/render! (ed)))

(defn- write-line! [st s]
  (line/erase! (ed))
  (theme/write (string s (theme/newline)))
  (line/render! (ed)))

(defn- emit-lines! [st lines]
  (line/erase! (ed))
  (each l lines
    (theme/write (string l (theme/newline))))
  (line/render! (ed)))

(defn- short-args [args]
  (def s (u/one-line (string/format "%j" (or args @{})) 70))
  s)

(defn- count-lines [s]
  (length (u/lines (string s))))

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

(defn- plural [n word]
  (string n " " word (if (= n 1) "" "s")))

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

(defn- tool-report
  "Per-tool summarization: what belongs on the headline, what is worth a
  preview, and how many lines were folded. Returns
  {:meta string :bad bool :preview @[styled-line ...] :folded int}."
  [name args content is-err]
  (def a (or args @{}))
  (case name
    "read"
    (if is-err
      {:meta (u/one-line content 60) :bad true :preview @[] :folded 0}
      {:meta (plural (or (read-total content) (length (u/lines content))) "line")
       :bad false :preview @[] :folded 0})

    "write"
    {:meta (if is-err (u/one-line content 60) "written") :bad is-err :preview @[] :folded 0}

    "edit"
    (do
      (def old-lines (u/lines (string (or (a :old) ""))))
      (def new-lines (u/lines (string (or (a :new) ""))))
      (def diff (array/concat
                 (map |(theme/red (string "- " $)) (first-n old-lines 6))
                 (map |(theme/green (string "+ " $)) (first-n new-lines 6))))
      {:meta (string (theme/green (string "+" (length new-lines))) " "
                     (theme/red (string "-" (length old-lines))))
       :bad is-err
       :preview (if is-err @[] diff)
       :folded (if is-err 0 (+ (length old-lines) (length new-lines)))})

    "bash"
    (do
      (def code (bash-exit content))
      (def body (body-lines content))
      (if (or is-err (and (number? code) (not= 0 code)))
        {:meta (string "exit " (or code "?"))
         :bad true
         :preview (map |(theme/red $) (last-n body 8))
         :folded 0}
        {:meta (if (empty? body) "ok" (plural (length body) "line"))
         :bad false
         :preview (if (and (not (empty? body)) (<= (length body) 8))
                    (map |(theme/dim (string/trim $)) (first-n body 2))
                    @[])
         :folded (if (> (length body) 2) (- (length body) 2) 0)}))

    "grep"
    (if (or is-err (string/find "no matches" content))
      {:meta (if is-err (u/one-line content 60) "no matches") :bad is-err :preview @[] :folded 0}
      (do
        (def hits (length (filter |(not (empty? (string/trim $))) (u/lines content))))
        {:meta (plural hits "hit")
         :bad false
         :preview (map |(theme/dim (string/trim $)) (first-n (u/lines content) 2))
         :folded (max 0 (- hits 2))}))

    "eval"
    {:meta (if is-err "" "ok")
     :bad is-err
     :preview (if (empty? (string/trim content)) @[]
                 (map |(theme/dim (string/trim $)) (first-n (u/lines content) 2)))
     :folded (max 0 (- (length (u/lines content)) 2))}

    {:meta "" :bad is-err
     :preview (if (empty? (string/trim content)) @[]
                 @[(theme/dim (u/one-line content 120))])
     :folded 0}))

(defn- make-ui [st]
  (def md @{:stream nil})
  (defn ensure-md []
    (or (md :stream)
        (let [s (theme/make-stream (fn [l] (theme/write (string l (theme/newline)))))]
          (put md :stream s)
          s)))
  (defn end-md []
    (when-let [s (md :stream)]
      ((s :flush))
      (put md :stream nil)))
  @{:mode :repl :json? false :quiet? false :color? (theme/enabled?)
    :delta (fn [t]
             (put st :streaming true)
             (when (st :status) (put st :status nil))
             (line/erase! (ed))
             (((ensure-md) :feed) t)
             (line/render! (ed)))
    :status (fn [s]
              (put st :status s)
              (when s (line/render! (ed))))
    :thinking (fn [t]
                (def n (+ (or (st :think-chars) 0) (length t)))
                (put st :think-chars n)
                (put st :status (string "thinking · " (theme/human-tokens n)))
                (line/render! (ed)))
    :end-stream (fn []
                  (put st :streaming false)
                  (line/erase! (ed))
                  (end-md)
                  (line/render! (ed)))
    :tool-start (fn [name args]
                  (line/erase! (ed))
                  (end-md)
                  (line/render! (ed))
                  (put st :streaming false)
                  (put st :tool-t0 (os/clock :monotonic))
                  (put st :tool-name name)
                  (put st :tool-target (tool-target name args))
                  (put st :tool-args args)
                  (put st :status (string name " " (u/one-line (tool-target name args) 40)))
                  (line/render! (ed)))
    :tool-end (fn [name result]
                (put st :status nil)
                (def started (or (st :tool-t0) (os/clock :monotonic)))
                (def ms (math/round (* 1000 (- (os/clock :monotonic) started))))
                (def is-err (result :is-error))
                (def content (string (or (result :content) "")))
                (def id (inc (or (st :output-id) 0)))
                (put st :output-id id)
                (array/push (st :outputs) {:id id :name name :content content
                                           :args (st :tool-args)})
                (when (> (length (st :outputs)) 30) (array/remove (st :outputs) 0 1))
                (def report (tool-report name (st :tool-args) content is-err))
                (def width (max 40 (term/width)))
                (def glyph (if (report :bad) (theme/red "✗") (theme/green "✓")))
                (def verb (theme/bold (theme/cyan (string/format "%-6s" name))))
                (def target (term/cut-ansi (theme/dim (or (st :tool-target) ""))
                                           (max 12 (- width 10 (length (report :meta)) 10))))
                (def meta (if (report :bad) (theme/red (report :meta)) (theme/dim (report :meta))))
                (def block @[""])
                (array/push block
                            (string "  " glyph " " verb " " target
                                    (if (empty? (report :meta)) "" (string "  " meta))
                                    " " (theme/rail "·") " "
                                    (theme/dim (if (< ms 1) "<1ms" (string ms "ms")))))
                (each p (report :preview)
                  (array/push block (string "  " (theme/rail "│ ")
                                           (term/cut-ansi p (max 20 (- width 8))))))
                (when (> (report :folded) 0)
                  (array/push block
                              (string "  " (theme/rail "│ ")
                                      (theme/dim (string "… +" (report :folded)
                                                         " lines (/expand " id ")")))))
                (emit-lines! st block))
    :info (fn [msg] (print-line! st (theme/dim (string "· " msg))))
    :error (fn [msg] (print-line! st (theme/red (string "! " msg))))
    :log (fn [level msg] (when (= level :warn) (print-line! st (theme/amber (string "! " msg)))))
    :event (fn [ev] nil)
    :banner (fn [text]
              (print-line! st (string (theme/bold (theme/green "ontrop"))
                                      (theme/dim " · Janet-native self-evolving agent")))
              (print-line! st (theme/dim "  /help 命令   ,expr 本地求值   !shell   @文件补全")))
    :state st})

(defn- snap-hook [st]
  (fn [c tag payload fiber]
    (when (and ((c :state) :snap-armed)
               (or (= tag :tool/exec) (= tag :llm/complete)))
      (put (c :state) :snap-armed false)
      (def r (protect (snap/take c fiber [tag payload] {:tag (string "repl-" (os/time))})))
      (if (r 0)
        (write-line! st (string "  " (theme/green "◈ snapshot ")
                                (theme/dim (string ((r 1) :path)))))
        (write-line! st (string "  " (theme/red "✗ snapshot ") (r 1)))))))

(defn- split-args [s]
  (def out @[])
  (def cur (buffer/new 32))
  (var quoted false)
  (var any false)
  (each b s
    (cond
      (= b 0x22) (do (set quoted (not quoted)) (set any true))
      (and (= b 0x20) (not quoted))
      (do
        (when (or any (> (length cur) 0))
          (array/push out (string cur))
          (buffer/clear cur)
          (set any false)))
      (do (buffer/push-byte cur b) (set any true))))
  (when (> (length cur) 0) (array/push out (string cur)))
  out)

(defn- resume-path! [st path]
  (def r (protect (((h/command (ctx) "resume") :run) (ctx) @[path])))
  (if (r 0)
    (print-line! st (string (r 1)))
    (print-line! st (theme/red (string "! " (r 1)))))
  (refresh! st)
  (line/render! (ed)))

(defn- resume-latest! [st]
  (def cur ((ctx) :session))
  (def ss (filter |(not= ($ :path) (cur :file)) (session/list-sessions)))
  (if (empty? ss)
    (do (print-line! st (theme/dim "  no other sessions; /new to start one"))
        (line/render! (ed)))
    (resume-path! st ((first ss) :path))))

(defn- open-session-picker [st]
  (def cur ((ctx) :session))
  (def ss (filter |(not= ($ :path) (cur :file)) (session/list-sessions)))
  (if (empty? ss)
    (do
      (print-line! st (theme/dim "  no other sessions; /new to start one"))
      (line/render! (ed)))
    (do
      (def items
        (map (fn [s]
               (def r (protect (session/summary (s :path))))
               (if r
                 (let [sum (r 1)]
                   {:label (sum :title)
                    :summary (string (s :name) " · " (u/ago (s :mtime))
                                     " · " (sum :events) " events")
                    :path (s :path)})
                 {:label (s :name) :summary (u/ago (s :mtime)) :path (s :path)}))
             (slice ss 0 (min 8 (length ss)))))
      (line/set-picker! (ed) items
                        (fn [item] (resume-path! st (item :path)))
                        "Resume session")
      (line/render! (ed)))))

(defn- cmd-run [st input]
  (def args (split-args (string/slice input 1)))
  (def name (first args))
  (def c (h/command (ctx) name))
  (if (nil? c)
    (print-line! st (string (theme/red "unknown command ") input
                            (theme/dim "  (/help)")))
    (do
      (line/erase! (ed))
      (def r (protect ((c :run) (ctx) (slice args 1))))
      (if (r 0)
        (do
          (def v (r 1))
          (def picker? (and (table? v) (= :sessions (v :picker))))
          (cond
            (= v :quit) (put st :quit true)
            picker? (if (st :tty?) (open-session-picker st) (resume-latest! st))
            (and v (string? v) (not (empty? v))) (theme/line v)
            nil)
          (unless picker? (refresh! st)))
        (theme/line (string (theme/red "! ") (r 1))))
      (line/render! (ed)))))

(defn- shell-run [st cmd]
  (line/erase! (ed))
  (def cwd (or (u/get-in (ctx) [:config :cwd]) (os/cwd)))
  (def p (os/spawn ["/bin/sh" "-c" (string "cd " (u/sh-quote cwd) " && " cmd)]
                   :p {:out :pipe :err :out}))
  (def out @"")
  (while true
    (def chunk (protect (ev/read (p :out) 4096 nil 120)))
    (if (or (not (chunk 0)) (nil? (chunk 1))) (break)
      (buffer/push-string out (chunk 1))))
  (os/proc-wait p)
  (def text (string out))
  (put ((ctx) :state) :last-shell text)
  (when (> (length text) 0)
    (theme/write (string (theme/dim text)))
    (def plain (term/strip-ansi text))
    (def clipped (u/truncate plain 4000 "\n[truncated]"))
    (session/append! ((ctx) :session) :user
                     {:content (string "[shell] " cmd "\n" clipped)
                      :shell true})
    (print-line! st (theme/dim "  ↳ recorded in shared context")))
  (line/render! (ed)))

(defn- start-turn [st text]
  (put st :busy true)
  (put ((ctx) :state) :busy true)
  (put ((ctx) :state) :cancelled false)
  (put st :status "thinking")
  (put st :t0 (os/time))
  (line/render! (ed))
  (ev/go (fn []
           (def r (try
                    [true (agent/run (st :agent) text {:on-effect (snap-hook st)})]
                    ([e f]
                     (when (os/getenv "ONTROP_DEBUG")
                       (eprint "REPL turn error: " e)
                       (each fr (debug/stacktrace f 25) (eprint "  " fr)))
                     [false e])))
           (put st :busy false)
           (put ((ctx) :state) :busy false)
           (put st :status nil)
           (line/erase! (ed))
           (if (r 0)
             (theme/line (theme/dim (string "· " (theme/human-ms (* 1000 (- (os/time) (st :t0))))
                                          " · " ((r 1) :steps)
                                         (if (= 1 ((r 1) :steps)) " step" " steps"))))
             (theme/line (string (theme/red "! ") (r 1))))
           (refresh! st)
           (line/render! (ed)))))

(defn- submit! [st text]
  (cond
    (empty? text) nil
    (= (in text 0) 0x2f) (cmd-run st text)      # /
    (= (in text 0) 0x2c)                        # ,
    (do
      (def res (live/eval-code (ctx) (string/slice text 1)))
      (print-line! st (live/render res)))
    (= (in text 0) 0x21) (shell-run st (string/slice text 1))  # !
    (st :busy)
    (do
      (array/push (((ctx) :state) :steer) text)
      (print-line! st (theme/dim "  ↑ queued as steering input")))
    (start-turn st text)))

# ---------------------------------------------------------------------------
# completion

(defn- walk-files [dir base depth acc]
  (when (<= depth 3)
    (each name (sort (os/dir dir))
      (unless (or (= name ".") (= name "..") (= name ".git") (= name "build")
                  (= name ".build") (= name "node_modules") (= name ".ontrop"))
        (def rel (if (empty? base) name (string base "/" name)))
        (def full (string dir "/" name))
        (def st (os/stat full :mode))
        (array/push acc rel)
        (when (= :directory st) (walk-files full rel (inc depth) acc)))))
  acc)

(defn- file-candidates [token]
  (def prefix (string/slice token 1))
  (def cwd (os/cwd))
  (def files (walk-files cwd "" 0 @[]))
  (def hits (filter |(string/has-prefix? prefix $) files))
  (map (fn [p]
         {:label (string "@" p)
          :insert (string "@" p " ")
          :summary ""})
       (slice hits 0 (min 8 (length hits)))))

(defn- command-candidates [token]
  (def prefix (string/slice token 1))
  (def out @[])
  (each c (h/commands (ctx))
    (when (string/has-prefix? prefix (c :name))
      (array/push out {:label (string "/" (c :name))
                       :insert (string "/" (c :name) " ")
                       :summary (or (c :summary) "")})))
  (slice out 0 (min 5 (length out))))

(defn- completer [st]
  (fn [buf cur]
    (def before (string/slice buf 0 cur))
    (def parts (string/split " " before))
    (def token (get parts (dec (length parts))))
    (cond
      (and (> (length before) 0) (= (in before 0) 0x2f) (= token before))
      (command-candidates token)
      (and (> (length token) 0) (= (in token 0) 0x40))
      (file-candidates token)
      nil)))

# ---------------------------------------------------------------------------
# main loop

(defn run
  "Run the interactive REPL. opts: :agent-opts"
  [&opt opts]
  (def opts (or opts @{}))
  (def st @{:busy false :status nil :quit false :frame 0 :tokens 0
            :outputs @[] :tool-t0 nil :t0 (os/time)})
  (set *state* st)
  (def ed* (line/make {:prompt prompt-fn
                       :complete (completer st)
                       :history (paths/history)
                       :silent (not (term/tty?))}))
  (put st :ed ed*)
  (def ui (make-ui st))
  (put st :ui ui)
  (def a (agent/make-agent (merge {:ui ui} (or (opts :agent-opts) @{}))))
  (put st :agent a)
  (put st :ctx (a :ctx))
  (put ((a :ctx) :state) :busy false)
  (put ((a :ctx) :state) :tool-outputs (st :outputs))
  (refresh! st)
  (def ch (ev/chan 128))
  (def tty? (term/tty?))
  (put st :tty? tty?)
  (theme/init! {:color (and tty?
                            (not= false (u/get-in (ctx) [:config :color] true)))})
  (when tty? (term/raw!) (term/ensure-width))
  (def cat (term/start-input ch))
  (when tty?
    ((ui :banner) "ontrop"))
  (line/render! ed*)
  (def spinner
    (ev/go (fn []
             (while (not (st :quit))
               (ev/sleep 0.12)
               (when (and (st :busy) (st :status) (not (st :streaming)))
                 (put st :frame (inc (st :frame)))
                 (line/render! ed*))))))
  (try
    (while (not (st :quit))
      (def key (ev/take ch))
      (cond
        (or (= key :eof) (nil? key)) (put st :quit true)
        :else
        (do
          (def action (line/handle! ed* key))
          (cond
            (= action :submit) (do
                                 (def text (line/submit! ed*))
                                 (submit! st text))
            (= action :eof) (put st :quit true)
            (= action :cancel) (do
                                 (if (st :busy)
                                   (do (put ((ctx) :state) :cancelled true)
                                       (print-line! st (theme/dim "  cancel requested")))
                                   (print-line! st (theme/dim "  ^C")))
                                 (line/render! ed*))
            :else (line/render! ed*)))))
    ([e f]
     (term/restore!)
     (eprint "repl error: " e)
     (each fr (debug/stacktrace f 20) (eprint "  " fr))))
  (line/save-history! ed* (paths/history))
  (term/restore!)
  (protect (os/proc-kill cat true))
  (when tty? (theme/line (theme/dim "bye")))
  st)
