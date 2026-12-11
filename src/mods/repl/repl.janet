
(import ../../kernel/util :as u)
(import ../../kernel/paths :as paths)
(import ../../kernel/core :as core)
(import ../../kernel/snapshot :as snap)
(import ../core/config :as config)
(import ../core/session :as session)
(import ../core/context :as context)
(import ../frontends/setup :as setup)
(import ./driver :as driver)
(import ./theme :as theme)
(import ./editor :as editor)
(import ./prompt-line :as prompt-line)
(import ./completion :as completion)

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

(def- interactive-bins
  "|ssh|sftp|mosh|vim|nvim|vi|nano|emacs|less|more|man|top|htop|btop|tmux|screen|lazygit|tig|fzf|claude|codex|opencode|sudo|su|irb|sqlite3|psql|mysql|zsh|bash|fish|")

(defn interactive-cmd? [cmd]
  (def toks (filter |(and (not (empty? $)) (not (string/find "=" $)))
                    (string/split " " (string/trim cmd))))
  (def base (last (string/split "/" (get toks 0 ""))))
  (def arg1 (get toks 1))
  (or (truthy? (string/find (string "|" base "|") interactive-bins))
      (and (nil? arg1) (truthy? (string/find (string "|" base "|") "|python|python3|node|janet|")))
      (and (= base "git") (or (= arg1 "commit") (truthy? (string/find " -i" cmd)) (truthy? (string/find " -p" cmd))))))

(defn kill-child-tree
  "Kill `proc` and every descendant."
  [proc]
  # os/proc-kill signals only the direct child, and pkill -P is not recursive
  # either. That is not enough: on Linux `sh -c "cd X && cmd"` keeps a shell
  # *and* the real command (two levels), so the grandchild gets reparented to
  # PID 1 and keeps running. macOS usually execs the shell away, which hides
  # the bug and is why this only failed on CI.
  #
  # Collect the whole subtree first, while the parent links still exist, then
  # signal it and finally the process itself.
  (def pid (proc :pid))
  (when pid
    (def script
      (string "( c() { for k in $(pgrep -P $1 2>/dev/null); do c $k; echo $k; done; }; "
              "for v in $(c " pid "); do kill -9 $v 2>/dev/null; done; "
              "kill -9 " pid " 2>/dev/null)"))
    (protect (os/execute ["/bin/sh" "-c" script] :p)))
  (protect (os/proc-kill proc true)))

(defn collapse-cr
  "Keep only the last CR frame of each line.

  `git --progress` writes one frame per update and separates frames with `\\r`,
  so one clone writes ~400 frames that a terminal renders as a single changing
  line. Keeping the text after the last `\\r` of each `\\n`-delimited line
  reproduces what the user saw instead of 400 lines of scrollback and a 400-line
  session event: a real clone of janet goes from 20,490 to 395 bytes.

  One trailing `\\r` is removed first as a CRLF terminator, so ordinary CRLF
  output keeps its text. A CR does not swallow the line, it only overwrites
  whatever precedes it on that line."
  [s]
  (if (empty? s)
    ""
    (do
      (defn strip-term [line]
        (def n (length line))
        (if (and (> n 0) (= 0x0d (in line (dec n))))
          (string/slice line 0 (dec n))
          line))
      (defn last-cr [line]
        (var at nil)
        (var from 0)
        (while true
          (def i (string/find "\r" line from))
          (if (nil? i) (break) (do (set at i) (set from (inc i)))))
        at)
      (def body (strip-term s))
      (def out (buffer/new (length s)))
      (var first? true)
      (each line (string/split "\n" body)
        (def l (strip-term line))
        (def cut (last-cr l))
        (unless first? (buffer/push-byte out 0x0a))
        (set first? false)
        (buffer/push-string out (if cut (string/slice l (inc cut)) l)))
      (string out))))

(defn quit-command?
  "True when the keys typed while a shell command ran spell a quit command."
  [keys]
  (def txt (string/trim (apply string (filter |(string? $) keys))))
  (truthy? (some |(= txt $) @["/quit" "/q" "/exit" "bye" "exit"])))

(defn run-repl [c o]
  (when (and (driver/tty?)
             (not (o :no-setup))
             (not (os/getenv "ONTROP_NO_SETUP"))
             (setup/needs? (c :config)))
    (def r (protect (setup/run!)))
    (unless (r 0) (print (string "setup skipped: " (r 1))))
    (put c :config (config/resolve (o :overrides))))

  (def st @{:busy false :status nil :quit false :frame 0 :tokens 0
            :outputs @[] :tool-t0 nil :t0 (os/time) :ctx c})
  (put (c :state) :repl/state st)
  (put (c :state) :busy false)
  (put (c :state) :tool-outputs (st :outputs))
  (core/on-dispose! (fn [] (put (c :state) :repl/state nil)))

  (defn refresh! []
    (put st :tokens (context/current-tokens c)))

  (def ed*
    (editor/make-editor
     {:ctx c
      :prompt (fn []
                (def busy? (st :busy))
                (def status (when (and busy? (not (st :streaming)))
                              (string (theme/spinner-frame (st :frame)) " " (or (st :status) "working"))))
                (prompt-line/render c {:tokens (st :tokens) :status status}))
      :complete (fn [buf cur] (completion/complete-for c buf cur))
      :history (paths/history)
      :silent (not (driver/tty?))}))
  (put st :ed ed*)

  (defn print-line! [s]
    (editor/erase! ed*)
    (theme/line s)
    (editor/render! ed*))

  (defn write-line! [s]
    (editor/erase! ed*)
    (theme/write (string s (theme/newline)))
    (editor/render! ed*))

  (defn snap-hook [cx tag payload fiber]
    (when (and ((cx :state) :snap-armed)
               (= tag :tool/exec))
      (def armed ((cx :state) :snap-armed))
      (put (cx :state) :snap-armed false)
      (def snap-tag (if (string? armed) armed (string "repl-" (os/time))))
      (def r (protect (snap/take cx fiber [tag payload] {:tag snap-tag})))
      (if (r 0)
        (let [info (r 1)
              w (info :world-tree)]
          (write-line! (string "  " (theme/green "◈ snapshot ")
                               (theme/accent snap-tag)
                               "  " (theme/dim (string "mind " (u/format-bytes (info :size))
                                                       (if w (string " · world " (string/slice w 0 7)) ""))))))
        (write-line! (string "  " (theme/red "✗ snapshot ") (r 1))))))

  (defn resume-path! [path]
    (def cmd (core/reg/get c :commands "resume"))
    (def r (protect ((cmd :run) c @[path])))
    (if (r 0)
      (print-line! (string (r 1)))
      (print-line! (theme/red (string "! " (r 1)))))
    (refresh!)
    (editor/render! ed*))

  (defn resume-latest! []
    (def cur (c :session))
    (def lst (filter |(not= ($ :path) (cur :file)) (session/list-sessions)))
    (if (empty? lst)
      (do (print-line! (theme/dim "  no other sessions; /new to start one"))
          (editor/render! ed*))
      (resume-path! ((first lst) :path))))

  (defn open-session-picker []
    (def cur (c :session))
    (def lst (filter |(not= ($ :path) (cur :file)) (session/list-sessions)))
    (if (empty? lst)
      (do (print-line! (theme/dim "  no other sessions; /new to start one"))
          (editor/render! ed*))
      (do
        (def items
          (map (fn [s]
                 (def r (protect (session/summary (s :path))))
                 (if (r 0)
                   (let [sum (r 1)]
                     {:label (sum :title)
                      :summary (string (s :name) " · " (u/ago (s :mtime)) " · " (sum :events) " events")
                      :path (s :path)})
                   {:label (s :name) :summary (u/ago (s :mtime)) :path (s :path)}))
               lst))
        (core/dispatch c :ui/pick
                       {:title "Resume session"
                        :items items
                        :on-select (fn [item] (resume-path! (item :path)))})
        (editor/render! ed*))))

  (defn cmd-run [input]
    (def args (split-args (string/slice input 1)))
    (def name (first args))
    (def cmd (core/reg/get c :commands name))
    (if (nil? cmd)
      (print-line! (string (theme/red "unknown command ") input (theme/dim "  (/help)")))
      (do
        (editor/erase! ed*)
        (def r (protect ((cmd :run) c (slice args 1))))
        (if (r 0)
          (do
            (def v (r 1))
            (def picker? (and (table? v) (= :sessions (v :picker))))
            (cond
              (= v :quit) (put st :quit true)
              picker? (if (st :tty?) (open-session-picker) (resume-latest!))
              (and v (string? v) (not (empty? v))) (theme/line v)
              nil)
            (unless picker? (refresh!)))
          (theme/line (string (theme/red "! ") (r 1))))
        (editor/render! ed*))))

  (def ch (ev/chan 128))
  (def tty? (driver/tty?))
  (put st :tty? tty?)
  (var inp nil)

  (def- max-shell-output (* 2 1024 1024))

  (defn- run-shell-stream
    "Run `sh-cmd` while still serving the keyboard.

    `shell-run` used to block the read loop inside one `ev/read` of up to 120s,
    so Ctrl+C and `/quit` typed during the command sat unread in the pty buffer
    and the process looked hung until the command finished. Here the pipe is
    read in short slices and the key channel is polled between them:

    - Ctrl+C kills the whole child tree and returns `:cancelled`.
    - A quit command kills it too and returns `:quit` so the REPL can exit.
    - Any other key is replayed after the command, so type-ahead still works.

    `on-chunk` receives each raw read as it arrives, which is what lets a caller
    render live progress for commands that stream (`git clone --progress`). It
    must not throw and must not read keys: the polling loop below owns both.

    `:out` is passed through `collapse-cr`, so CR-overwritten progress frames do
    not reach the session log or the scrollback. A progress bar that redraws
    itself 400 times is one line of value, not 400 lines of noise.
    "
    [ch c sh-cmd &opt on-chunk]

    (def r (protect (os/spawn ["/bin/sh" "-c" sh-cmd] :p {:out :pipe :err :out})))
    (unless (r 0)
      (break {:code 1 :out (string "spawn failed: " (r 1)) :cancelled false :quit false}))
    (def proc (r 1))
    (def procs (u/get-in c [:state :active-procs]))
    (when procs (put procs proc true))
    (def out @"")
    (var cancelled false)
    (var quit? false)
    (def pending @[])
    (def slice 0.05)
    (var running true)
    (var eof false)
    
    (while running
      # 1. Drain whatever the child has produced so far.
      (var more true)
      (var got-data false)
      (while more
        (def read (protect (ev/read (proc :out) 4096 nil 0.001)))
        (cond
          (not (read 0)) (set more false)                 # timed out: no data
          (nil? (read 1)) (do (set more false) (set eof true))  # EOF: child is done
          (do (set got-data true)
              (when (< (length out) max-shell-output)
                (buffer/push-string out (read 1)))
              (when on-chunk
                (protect (on-chunk (read 1)))))))
      # 2. Serve pending keys. `ev/count` is a non-blocking peek, so this
      #    needs no timer fiber: a per-slice `ev/go` timer leaks a fiber per
      #    key poll and those fibers keep `janet_loop` alive forever, which is
      #    exactly the "quit hangs" bug this function exists to fix.
      # `ev/count` is a cheap non-blocking peek; `ev/take` on an empty channel
      # blocks forever, so it is only called while count says a value exists.
      (var keys-left (ev/count ch))
      (while (> keys-left 0)
        (def key (ev/take ch))
        (-- keys-left)
        (cond
          (= key :ctrl-c) (do (kill-child-tree proc) (set cancelled true) (set running false))
          (or (= key :eof) (nil? key)) (do (kill-child-tree proc) (set cancelled true) (set running false))
          (do (array/push pending key)
              (when (quit-command? pending)
                (kill-child-tree proc) (set quit? true) (set running false))))
        (when (not running) (set keys-left 0)))
      # The child closed its pipe: the command is done, stop polling.
      (when eof (set running false))
      (when (and running (not got-data)) (ev/sleep slice)))
    # Flush what is left, then reap.
    (var more true)
    (while more
      (def read (protect (ev/read (proc :out) 4096 nil 0.2)))
      (cond
        (not (read 0)) (set more false)
        (nil? (read 1)) (set more false)
        (when (< (length out) max-shell-output) (buffer/push-string out (read 1)))
        (when on-chunk (protect (on-chunk (read 1))))))
    (def code (protect (os/proc-wait proc)))
    (when procs (put procs proc nil))
    # Hand back buffered keys without blocking on a full channel.
    (each k pending
      (when (< (ev/count ch) (ev/capacity ch))
        (protect (ev/give ch k))))
    
    {:code (if (code 0) (code 1) 137)
     :out (collapse-cr (string out))
     :cancelled cancelled
     :quit quit?})

  (defn shell-run [cmd &opt opts]
    (editor/erase! ed*)
    (def cwd (or (u/get-in c [:config :cwd]) (os/cwd)))
    (def sh-cmd (string "cd " (u/sh-quote cwd) " && " cmd))
    (var code 0)
    (var text "")
    (if (and tty? (interactive-cmd? cmd))
      (if (os/getenv "TMUX")
        (set code (os/execute ["tmux" "split-window" "-h" "-c" cwd "/bin/sh" "-c" cmd] :p))
        (do
          (driver/stop-input! inp)
          (driver/restore!)
          (set code (os/execute ["/bin/sh" "-c"
                                 (string "if command -v tmux >/dev/null 2>&1; then exec tmux new-session -c "
                                         (u/sh-quote cwd) " " (u/sh-quote cmd)
                                         "; else " sh-cmd "; fi")]
                                :p))
          (driver/raw!)
          (driver/ensure-width)
          (set inp (driver/start-input ch))))
      (do
        (def run (run-shell-stream ch c sh-cmd (when opts (opts :on-chunk))))
        (set code (run :code))
        (set text (run :out))
        (when (run :quit) (put st :quit true))
        (put (c :state) :last-shell text)
        (when (> (length text) 0)
          (theme/write (string (theme/dim text)))
          (unless (and opts (opts :quiet-record))
            (session/append! (c :session) :user
                             {:content (string "[shell] " cmd "\n" (u/truncate (driver/strip-ansi text) 4000 "\n[truncated]")) :shell true})
            (print-line! (theme/dim "  ↳ recorded in shared context"))))))
    (when (and (not= 0 code) opts (opts :show-exit))
      (theme/line (theme/red (string "  ✗ exit " code))))
    (editor/render! ed*)
    {:code code :out text :cmd cmd})

  (defn abort-inflight!
    "Cancel the running turn and kill its child processes (`curl`, tools).
    Exit paths must call this: the REPL loop returns at `:quit`, but
    `janet_loop` only finishes once every fiber is done, so a turn parked in a
    blocking `ev/read` on a child's pipe would hold the process for the whole
    tool timeout (1-2 minutes) after `bye`.

    Only an interactive quit cancels: a piped script (`ontrop < script`) sends
    its whole stdin at once, so the turn is still running when the last line is
    read. There the old drain-the-turn behaviour is the intended one."
    []
    # Kill the child trees *before* the cancel flag is visible. The bash tool
    # reacts to `:cancelled` by killing its own direct child, which reparents
    # the grandchildren to PID 1 and makes any parent-link walk miss them.
    (when-let [procs (u/get-in c [:state :active-procs])]
      (eachp [proc _] procs
        (kill-child-tree proc)))
    (put (c :state) :cancelled true)
    (when (core/handled? c :llm/abort)
      (protect (core/dispatch c :llm/abort @{})))
    (put st :busy false)
    (put st :status nil)
    (put (c :state) :busy false)
    true)

  (defn start-turn [text]
    (put st :busy true)
    (put st :think-chars 0)
    (put (c :state) :busy true)
    (put (c :state) :cancelled false)
    (put st :status "thinking")
    (put st :t0 (os/time))
    (editor/render! ed*)
    (ev/go (fn []
             (def r (try
                      [true (core/dispatch c :agent/turn {:input text :opts {:on-effect snap-hook}})]
                      ([e f]
                       (when (os/getenv "ONTROP_DEBUG")
                         (eprint "REPL turn error: " e)
                         (each fr (debug/stacktrace f 25) (eprint "  " fr)))
                       [false e])))
             (put st :busy false)
             (put st :think-chars 0)
             (put (c :state) :busy false)
             (put st :status nil)
             (editor/erase! ed*)
             (if (r 0)
               (theme/line (theme/dim
                            (string "· " (theme/human-ms (* 1000 (- (os/time) (st :t0))))
                                    " · " ((r 1) :steps)
                                    (if (= 1 ((r 1) :steps)) " step" " steps"))))
               (theme/line (string (theme/red "! ") (r 1))))
             (refresh!)
             (editor/render! ed*))))

  (defn default-submit! [text]
    (cond
      (empty? text) nil
      (= (in text 0) 0x2f) (cmd-run text)
      (= (in text 0) 0x2c)
      (do
        (def res (core/dispatch c :live/eval {:code (string/slice text 1)}))
        (print-line! (if (res :ok)
                       (string (theme/dim "=> ") (res :value))
                       (theme/red (string "! " (res :error))))))
      (= (in text 0) 0x21)
      # `!cmd` must go through the `:repl/shell` effect, not straight to
      # `shell-run`: the effect is the documented shell entry point, and mods
      # intercept it to add progress rendering, recording, sandboxing. Calling
      # the local fn directly made every mod invisible in chat-first mode while
      # it still worked in shell-first (which dispatches).
      (core/dispatch c :repl/shell {:cmd (string/slice text 1)})
      (st :busy)
      (do
        (array/push ((c :state) :steer) text)
        (print-line! (theme/dim "  ↑ queued as steering input")))
      (start-turn text)))

  (put st :handlers
       @{:shell (fn [p] (shell-run (p :cmd) p))
         :print (fn [p] (print-line! (p :text)))
         :submit (fn [p] (default-submit! (p :text)))})

  (defn submit! [text]
    (core/dispatch c :repl/submit {:text text}))

  (refresh!)
  (theme/setup-color! {:color (and tty? (not= false (u/get-in c [:config :color] true)))})
  (when tty? (driver/raw!) (driver/ensure-width))
  (set inp (driver/start-input ch))
  (try
    (do
      (when (and tty? (core/handled? c :ui/banner))
        (core/dispatch c :ui/banner {:text "ontrop"}))
      (editor/render! ed*)
      (ev/go (fn []
               (while (not (st :quit))
                 (ev/sleep 0.12)
                 (when (and (st :busy) (st :status) (not (st :streaming)))
                   (put st :frame (inc (st :frame)))
                   (editor/render! ed*)))))
      (while (not (st :quit))
        (def key (ev/take ch))
        (if (or (= key :eof) (nil? key))
          (put st :quit true)
          (do
            (def action (editor/handle! ed* key))
            (cond
              (= action :submit) (submit! (editor/submit! ed*))
              (= action :eof) (put st :quit true)
              (= action :cancel) (do
                                   (if (st :busy)
                                     (do
                                       (abort-inflight!)
                                       (print-line! (theme/dim "  cancel requested")))
                                     (print-line! (theme/dim "  ^C")))
                                   (editor/render! ed*))
              :else (editor/render! ed*))))))
    ([e f]
     (put st :quit true)
     (when tty? (protect (abort-inflight!)))
     (driver/restore!)
     (eprint "repl error: " e)
     (each fr (debug/stacktrace f 20) (eprint "  " fr))))
  (put st :quit true)
  (when tty? (abort-inflight!))
  (put st :handlers nil)
  (editor/save-history! ed* (paths/history))
  (driver/restore!)
  (driver/stop-input! inp)
  (when tty? (theme/line (theme/dim "bye")))
  st)

(defn init! [ctx]
  (core/handle ctx :repl/shell
               (fn [p _ c]
                 (when-let [f (u/get-in c [:state :repl/state :handlers :shell])]
                   (f p))))
  (core/handle ctx :repl/print
               (fn [p _ c]
                 (when-let [f (u/get-in c [:state :repl/state :handlers :print])]
                   (f p))))
  (core/handle ctx :repl/submit
               (fn [p _ c]
                 (when-let [f (u/get-in c [:state :repl/state :handlers :submit])]
                   (f p))))
  (core/handle ctx :app/start
               (fn [payload next ctx]
                 (def o (payload :opts))
                 (if (= :repl (o :mode))
                   (run-repl ctx o)
                   (next payload))))
  nil)
