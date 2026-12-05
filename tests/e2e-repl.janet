
(import ./harness :as t)
(import ../src/kernel/util :as u)
(import ../src/kernel/core :as core)
(import ../src/kernel/mods :as mods)
(import ../src/main :as app)
(import ../src/mods/core/session :as session)
(import ../src/mods/core/context :as context)
(import ../src/mods/repl/driver :as driver)
(import ../src/mods/repl/editor :as editor)
(import ../src/mods/repl/repl :as repl)
(import ../src/mods/repl/picker :as picker)
(import ../src/mods/repl/commands :as commands)
(import ../src/mods/repl/prompt-line :as prompt-line)
(import ../src/mods/repl/theme :as theme)

(t/test "persistent ,expr env: (defn cow ...) persists across evaluations"
  (fn []
    (def tmp (string "/tmp/ontrop-repl-cow-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (def ctx (app/make-runtime {:profile :repl :overrides @{:provider :mock} :safe true}))

    (def r1 (core/dispatch ctx :live/eval {:code "(defn cow [] \"  ^__^\\n  (oo)\\\\_______\")"}))
    (t/eq true (r1 :ok))
    (def r2 (core/dispatch ctx :live/eval {:code "(cow)"}))
    (t/eq true (r2 :ok))
    (t/ok (string/find "^__^" (r2 :value)))

    (t/eq nil (core/reg/get ctx :tools "cow"))
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "live defun hot-swap updates prompt-line/render & theme/human-tokens immediately"
  (fn []
    (def tmp (string "/tmp/ontrop-repl-hs-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (def ctx (app/make-runtime {:profile :repl :overrides @{:provider :mock} :safe true}))

    (t/eq "1.5k" (theme/human-tokens 1500))
    (core/scope :mod/custom-theme
      (core/defun theme/human-tokens [n] (string n "tok")))
    (t/eq "1500tok" (theme/human-tokens 1500))

    (core/scope :mod/custom-prompt
      (core/defun prompt-line/render [c &opt o] "CUSTOM> "))
    (t/eq "CUSTOM> " (prompt-line/render ctx))

    (core/dispose! :mod/custom-theme)
    (core/dispose! :mod/custom-prompt)
    (t/eq "1.5k" (theme/human-tokens 1500))
    (t/ok (string/find "ontrop" (prompt-line/render ctx)))
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "disposing :repl/commands removes all slash commands; re-init restores them"
  (fn []
    (def tmp (string "/tmp/ontrop-cmd-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (def ctx (app/make-runtime {:profile :repl :overrides @{:provider :mock} :safe true}))
    (t/ok (core/reg/get ctx :commands "help"))
    (t/ok (core/reg/get ctx :commands "undo"))
    (core/dispose! :repl/commands)
    (t/eq nil (core/reg/get ctx :commands "help"))
    (t/eq nil (core/reg/get ctx :commands "undo"))
    (core/scope :repl/commands (commands/init! ctx))
    (t/ok (core/reg/get ctx :commands "help"))
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "/undo succeeds without crashing with 1 or 2+ user turns"
  (fn []
    (def tmp (string "/tmp/ontrop-undo-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (def ctx (app/make-runtime {:profile :repl :overrides @{:provider :mock :mock-script @[{:content "r1"} {:content "r2"}]} :safe true}))
    (def undo-fn ((core/reg/get ctx :commands "undo") :run))
    (t/ok (string? (undo-fn ctx @[])))
    (core/dispatch ctx :agent/turn {:input "turn 1"})
    (def res1 (undo-fn ctx @[]))
    (t/ok (string/find "rewound" res1))
    (core/dispatch ctx :agent/turn {:input "turn 2"})
    (def res2 (undo-fn ctx @[]))
    (t/ok (string/find "rewound" res2))
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "/resume survives corrupt .janetl and picker filters & scrolls across >10 items"
  (fn []
    (def tmp (string "/tmp/ontrop-res-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (u/ensure-dir (string tmp "/sessions"))
    (u/write-file (string tmp "/sessions/bad.janetl") "((unclosed paren\n")
    (def s2 (session/make-session {:file (string tmp "/sessions/good.janetl")}))
    (session/append! s2 :user {:content "hello good session"})
    (session/save-session s2)
    (t/eq (string tmp "/sessions/good.janetl") (session/resolve-session "hello good"))

    (def items (map (fn [i] {:label (string "item-" i) :summary (string "sum-" i) :value i})
                    (range 0 15)))
    (var picked nil)
    (def pk (picker/make-picker items (fn [it] (set picked (it :value))) "Test"))
    (t/eq 15 (length (picker/filtered-items pk)))
    (each ch ["1" "4"] (picker/handle-key! pk ch))
    (def vis (picker/filtered-items pk))
    (t/eq 1 (length vis))
    (t/eq "item-14" ((vis 0) :label))
    (picker/handle-key! pk :enter)
    (t/eq 14 picked)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "driver decoder handles split ESC O safely and decodes bracketed paste"
  (fn []
    (def dec (driver/make-decoder))
    (t/eq @[] (dec "\x1bO"))
    (t/eq @[:up] (dec "A"))
    (t/eq @[:ctrl-o] (dec "\x0f"))
    (def pasted (dec "\x1b[200~line1\nline2\x1b[201~"))
    (t/eq 1 (length pasted))
    (t/eq "line1\nline2" ((pasted 0) :paste))

    (def paste-tmp (string "/tmp/ontrop-paste-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (setdyn :ontrop/paste-dir paste-tmp)
    (def ed (editor/make-editor {:silent true}))
    (editor/handle! ed (pasted 0))
    (def collapsed (editor/value ed))
    (t/ok (string/has-prefix? "@" collapsed))
    (t/ok (string/has-suffix? " " collapsed))
    (t/eq "line1\nline2" (u/read-file (string/slice collapsed 1 (- (length collapsed) 1))))
    (editor/reset! ed)
    (editor/handle! ed {:paste "one short line"})
    (t/eq "one short line" (editor/value ed))
    (setdyn :ontrop/paste-dir nil)
    (protect (os/execute ["/bin/rm" "-rf" paste-tmp] :p))
    (t/eq @[:cmd-v] (dec "\x1b[118;9u"))
    (t/eq @[:cmd-c] (dec "\x1b[99;9u"))
    (t/ok (repl/interactive-cmd? "ssh mac-mini"))
    (t/ok (repl/interactive-cmd? "vim foo.txt"))
    (t/not-ok (repl/interactive-cmd? "python3 -m unittest"))))

(t/test "real PTY interactive REPL boots, renders prompt, evals ,expr, and quits cleanly"
  (fn []
    (def tmp (string "/tmp/ontrop-pty-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (u/ensure-dir tmp)
    (def bin (if (os/stat "./build/ontrop" :mode)
               "[\"./build/ontrop\", \"--provider\", \"mock\", \"--no-setup\", \"--safe\"]"
               "[\".build/janet-1.43.1/build/janet\", \"src/main.janet\", \"--provider\", \"mock\", \"--no-setup\", \"--safe\"]"))
    (def py
      (string
       "import os, pty, select, subprocess, sys, time, fcntl, termios, struct\n"
       "master, slave = pty.openpty()\n"
       "fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 100, 0, 0))\n"
       "env = dict(os.environ)\n"
       "env['HOME'] = " (string/format "%q" tmp) "\n"
       "env['ONTROP_NO_SETUP'] = '1'\n"
       "p = subprocess.Popen(" bin ", stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)\n"
       "os.close(slave)\n"
       "out = bytearray()\n"
       "def drain(dur=0.25):\n"
       "    end = time.time() + dur\n"
       "    while time.time() < end:\n"
       "        r, _, _ = select.select([master], [], [], 0.05)\n"
       "        if master in r:\n"
       "            try:\n"
       "                chunk = os.read(master, 4096)\n"
       "                if not chunk: break\n"
       "                out.extend(chunk)\n"
       "            except OSError: break\n"
       "drain(0.6)\n"
       "for msg in [b'/help\\r', b', (+ 20 22)\\r', b'\\x0f', b'\\x0f', b'/quitx\\x7f\\r']:\n"
       "    os.write(master, msg)\n"
       "    drain(0.35)\n"
       "rc = p.wait(timeout=5)\n"
       "drain(0.1)\n"
       "os.close(master)\n"
       "text = out.decode('utf-8', 'replace')\n"
       "sys.stdout.write(text)\n"
       "sys.exit(rc)\n"))
    (def py-path (string tmp "/pty_test.py"))
    (u/write-file py-path py)
    (def proc (os/spawn ["python3" py-path] :p {:out :pipe :err :out}))
    (def buf @"")
    (while true
      (def chunk (protect (ev/read (proc :out) 4096 nil 10)))
      (if (or (not (chunk 0)) (nil? (chunk 1))) (break)
        (buffer/push-string buf (chunk 1))))
    (def rc (os/proc-wait proc))

    (def out (driver/strip-ansi (string buf)))
    (t/eq 0 rc)
    (t/ok (string/find "Janet-native self-evolving agent" out))
    (t/ok (string/find "=> 42" out))
    (t/ok (string/find "tool output folded (Ctrl+O to expand)" out))
    (t/ok (string/find "tool output expanded (Ctrl+O to fold)" out))
    (t/ok (string/find "bye" out))
    (t/eq nil (string/find "nil called with" out))
    (t/eq nil (string/find "repl error:" out))
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "examples/shell-first.janet turns ontrop into an AI Eshell and cleans up on /disable"
  (fn []
    (def tmp (string "/tmp/ontrop-eshell-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (def sub (string tmp "/work/sub"))
    (u/ensure-dir sub)
    (u/ensure-dir (string tmp "/mods"))
    (u/ensure-dir (string tmp "/sessions"))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (def old-cwd (os/cwd))
    (try
      (do
        (def ctx (app/make-runtime {:profile :repl
                                    :overrides @{:provider :mock :cwd (string tmp "/work")
                                                 :mock-script @[{:content "saw hi-eshell"}
                                                                {:content "hash-ok"}]}
                                    :safe true}))
        (def src (u/read-file (string old-cwd "/examples/shell-first.janet")))
        (def r (mods/save-mod! ctx "shell-first" src))
        (t/eq true (r :ok))
        (t/ok (core/reg/get ctx :commands "shell"))
        (t/ok (string/find "sh work" (prompt-line/render ctx)))

        (var llm-calls 0)
        (put (ctx :state) :repl/state
             @{:handlers
               @{:shell (fn [p]
                          (def proc (os/spawn ["/bin/sh" "-c" (string "cd " (u/sh-quote (os/cwd)) " && " (p :cmd))]
                                              :p {:out :pipe :err :out}))
                          (def buf @"")
                          (while true (def c (ev/read (proc :out) 4096)) (if (nil? c) (break) (buffer/push-string buf c)))
                          {:code (os/proc-wait proc) :out (string buf) :cmd (p :cmd)})
                 :print (fn [_] nil)
                 :submit (fn [p]
                           (++ llm-calls)
                           (core/dispatch ctx :agent/turn {:input (p :text)}))}})

        (core/dispatch ctx :repl/submit {:text "echo hi-eshell"})
        (core/dispatch ctx :repl/submit {:text "cd sub"})
        (t/eq (os/realpath sub) (os/realpath (os/cwd)))
        (core/dispatch ctx :repl/submit {:text "export MY_ESHELL_VAR=ok-42"})
        (t/eq "ok-42" (os/getenv "MY_ESHELL_VAR"))
        (t/eq 0 llm-calls)

        (def sys (context/system-prompt ctx))
        (t/ok (string/find "echo hi-eshell" sys))
        (t/ok (string/find "hi-eshell" sys))

        (def chat-res (core/dispatch ctx :repl/submit {:text "刚才输出了啥？"}))
        (t/eq 1 llm-calls)
        (t/eq "saw hi-eshell" (chat-res :content))
        (core/dispatch ctx :repl/submit {:text "# echo 为什么"})
        (t/eq 2 llm-calls)

        (mods/disable-mod! "shell-first")
        (t/eq nil (core/reg/get ctx :commands "shell"))
        (t/eq nil (string/find "sh work" (prompt-line/render ctx)))

        (os/cd old-cwd)
        (def sctx (app/make-runtime {:profile :repl :shell true :overrides @{:provider :mock} :safe true}))
        (t/eq true (u/get-in sctx [:state :shell-first/on]))
        (t/ok (core/reg/get sctx :commands "shell"))

        (os/cd old-cwd)
        (protect (os/execute ["/bin/rm" "-rf" tmp] :p)))
      ([e _]
       (os/cd old-cwd)
       (protect (os/execute ["/bin/rm" "-rf" tmp] :p))
       (error e)))))

(t/test "editor window fits the width, maps CJK/CRLF cursor bytes exactly, and caps a 200 KB buffer"
  (fn []
    (defn win [buf cur avail]
      (def ed (editor/make-editor {:silent true}))
      (put ed :buf buf)
      (put ed :cur cur)
      (editor/visible-window ed avail))

    (def crlf (win "a\r\nb" 4 40))
    (t/eq "a ↵ b" (crlf :text))
    (t/eq "" (crlf :pre))
    (t/eq 5 (crlf :cursor))

    (def cjk (win "中文\nabc" (length "中文\nabc") 40))
    (t/eq "中文 ↵ abc" (cjk :text))
    (t/eq 10 (cjk :cursor))

    (def big (string/repeat "x" 200000))
    (def t0 (os/clock))
    (def tail (win big (length big) 40))
    (def ms (* 1000 (- (os/clock) t0)))
    (t/ok (<= (+ (driver/display-width (tail :pre))
                 (driver/display-width (tail :text)))
              40))
    (t/eq "…" (tail :pre))
    (t/ok (< ms 500) (string "render took " ms " ms"))

    (def head (win big 0 40))
    (t/eq "" (head :pre))
    (t/eq 0 (head :cursor))
    (t/ok (string/has-suffix? "…" (head :text)))
    (t/ok (< (length (head :text)) 1000) (string "head window wrote " (length (head :text)) " bytes"))))

(t/test "Ctrl+O toggles one tool output both ways, incl. struct-backed state"
  (fn []
    (def tmp (string "/tmp/ontrop-ctrlo-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (setdyn :ontrop/mods-dir (string tmp "/mods"))
    (setdyn :ontrop/session-dir (string tmp "/sessions"))
    (def ctx (app/make-runtime {:profile :repl :overrides @{:provider :mock :color false} :safe true}))

    (def st @{:busy false :status nil :quiet true :outputs @[] :tool-t0 nil :t0 (os/time) :ctx ctx})
    (put (ctx :state) :repl/state st)
    (put (ctx :state) :tool-outputs (st :outputs))

    (def ctrl-o ((some |(when (= :ctrl-o ($ :key)) $) (core/reg/list ctx :repl/keys)) :fn))
    (defn tool-end! [content]
      (core/dispatch ctx :ui/tool-end
                     {:name "bash" :result {:content content :is-error false}})
      (last (st :outputs)))

    # bash with >2 body lines folds: preview 2 lines, rest counted.
    (def body (string/join (map |(string "line-" $) (range 0 20)) "\n"))
    (core/dispatch ctx :ui/tool-start {:name "bash" :arguments @{:command "x"}})
    (def item (tool-end! (string body "\nexit: 0\n")))
    (t/eq false (item :expanded) "starts folded")
    (t/ok (> (item :folded) 0) "fold count recorded")

    (t/eq :handled (ctrl-o nil ctx))
    (t/eq true (item :expanded) "Ctrl+O expands")
    (t/eq true (u/get-in ctx [:state :repl/verbose-tools]))

    (t/eq :handled (ctrl-o nil ctx))
    (t/eq false (item :expanded) "Ctrl+O folds back")
    (t/eq false (u/get-in ctx [:state :repl/verbose-tools]))

    # A struct item (restored image / hand-built state) must not panic.
    (array/push (st :outputs) {:id 999 :name "bash" :content body :preview @[] :folded 3 :expanded false})
    (def err (protect (ctrl-o nil ctx)))
    (t/eq true (err 0) (string "no error, got: " (err 1)))
    (def struct-item (last (st :outputs)))
    (t/eq true (struct-item :expanded) "struct item toggled")
    (t/eq nil (string/find "expected array, table or buffer" (string (err 1))))

    (core/dispose! :repl/markdown)
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "quitting during an in-flight turn kills the running tool child"
  (fn []
    (def tmp (string "/tmp/ontrop-quit-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (u/ensure-dir tmp)
    (u/ensure-dir (string tmp "/mods"))
    (u/ensure-dir (string tmp "/sessions"))
    # The mock turn parks inside `bash sleep 120`. Quitting must kill that
    # child, otherwise `janet_loop` waits for the fiber for the whole timeout
    # (a live curl behaves exactly the same way).
    (def script (string tmp "/script.janet"))
    (u/write-file script
                  (string "@[{:content \"\"\n"
                          "   :tool-calls @[{:id \"c1\" :name \"bash\"\n"
                          "                  :arguments @{:command \"sleep 120\" :timeout 120}}]}\n"
                          "  {:content \"done\"}]\n"))
    (def bin (if (os/stat "./build/ontrop" :mode)
               (string "./build/ontrop --provider mock --no-setup --safe --script "
                       (u/sh-quote script))
               (string ".build/janet-1.43.1/build/janet src/main.janet --provider mock"
                       " --no-setup --safe --script " (u/sh-quote script))))
    (def py
      (string
       "import os, pty, select, subprocess, sys, time, fcntl, termios, struct\n"
       "master, slave = pty.openpty()\n"
       "fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 100, 0, 0))\n"
       "env = dict(os.environ)\n"
       "env['HOME'] = " (string/format "%q" tmp) "\n"
       "env['ONTROP_NO_SETUP'] = '1'\n"
       "p = subprocess.Popen(['/bin/sh', '-c', " (string/format "%q" bin) "], stdin=slave,"
       " stdout=slave, stderr=slave, env=env, close_fds=True)\n"
       "os.close(slave)\n"
       "seen = bytearray()\n"
       "def drain(dur=0.1):\n"
       "    end = time.time() + dur\n"
       "    while time.time() < end:\n"
       "        r, _, _ = select.select([master], [], [], 0.02)\n"
       "        if master in r:\n"
       "            try:\n"
       "                chunk = os.read(master, 4096)\n"
       "                if not chunk: return False\n"
       "                seen.extend(chunk)\n"
       "            except OSError: return False\n"
       "    return True\n"
       "drain(0.8)\n"
       "os.write(master, b'run it\\r')\n"
       "# Wait until the tool call is genuinely in flight before quitting.\n"
       "inflight = False\n"
       "deadline = time.time() + 10\n"
       "while time.time() < deadline and not inflight:\n"
       "    drain(0.1)\n"
       "    inflight = b'sleep 120' in seen\n"
       "print('INFLIGHT', inflight)\n"
       "# Snapshot this run's descendants *now*: after the quit, an orphan has\n"
       "# been reparented to PID 1 and is no longer reachable from p.pid.\n"
       "def tree(root):\n"
       "    out, todo = set(), [root]\n"
       "    while todo:\n"
       "        cur = todo.pop()\n"
       "        kids = subprocess.run(['/bin/sh', '-c', 'pgrep -P %d' % cur],\n"
       "                              capture_output=True, text=True).stdout.split()\n"
       "        for k in kids:\n"
       "            k = int(k)\n"
       "            if k not in out:\n"
       "                out.add(k); todo.append(k)\n"
       "    return out\n"
       "kids = tree(p.pid)\n"
       "print('DESCENDANTS', len(kids))\n"
       "t0 = time.time()\n"
       "os.write(master, b'/quit\\r')\n"
       "# Keep draining: a full pty buffer would block the child before it exits.\n"
       "while p.poll() is None and time.time() - t0 < 15:\n"
       "    drain(0.05)\n"
       "print('ELAPSED %.2f' % (time.time() - t0))\n"
       "print('RC', p.poll())\n"
       "time.sleep(0.5)\n"
       "alive = [k for k in kids\n"
       "         if subprocess.run(['/bin/sh', '-c', 'kill -0 %d 2>/dev/null' % k]).returncode == 0]\n"
       "print('ORPHANS', len(alive))\n"
       "if p.poll() is None: p.kill()\n"
       "sys.exit(0)\n"))
    (def py-path (string tmp "/quit_test.py"))
    (u/write-file py-path py)
    (def proc (os/spawn ["python3" py-path] :p {:out :pipe :err :out}))
    (def buf @"")
    (while true
      (def chunk (protect (ev/read (proc :out) 4096 nil 60)))
      (if (or (not (chunk 0)) (nil? (chunk 1))) (break)
        (buffer/push-string buf (chunk 1))))
    (os/proc-wait proc)
    (def out (string buf))
    (t/ok (string/find "INFLIGHT True" out)
          (string "the tool call never reached the in-flight state: " (u/one-line out 300)))
    (def m (string/find "ELAPSED " out))
    (t/ok m "measured elapsed time")
    (def elapsed (if m (or (scan-number (first (u/lines (string/slice out (+ m 8))))) 99) 99))
    (t/ok (< elapsed 6) (string "exit took " elapsed "s; the in-flight tool child must be killed"))
    (def dm (string/find "DESCENDANTS " out))
    (t/ok dm "the in-flight run had descendants to measure")
    (def ndesc (if dm (or (scan-number (first (u/lines (string/slice out (+ dm 12))))) 0) 0))
    (t/ok (> ndesc 0) (string "expected a live child tree, saw " ndesc " descendants"))
    (def om (string/find "ORPHANS " out))
    (t/ok om "measured surviving children")
    (def orphans (if om (or (scan-number (first (u/lines (string/slice out (+ om 8))))) 99) 99))
    (t/eq 0 orphans "the tool's grandchildren must not survive the quit")
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/test "kill-child-tree reaches grandchildren, not just direct children"
  (fn []
    # Linux keeps `sh -c "cd X && cmd"` as two processes; macOS usually execs
    # the shell away. A one-level kill leaves the real command orphaned, which
    # is why this only failed on CI.
    (def p (os/spawn ["/bin/sh" "-c" "/bin/sh -c \"sleep 45; true\"; true"]
                     :p {:out :pipe :err :out}))
    (ev/sleep 0.4)
    (def victims @[])
    # os/execute drops stdout, so read pgrep through a pipe.
    (defn kids-of [pid]
      (def sp (os/spawn ["/bin/sh" "-c" (string "pgrep -P " pid " || true")]
                        :p {:out :pipe :err :out}))
      (def buf @"")
      (while true
        (def chunk (ev/read (sp :out) 4096))
        (if (nil? chunk) (break) (buffer/push-string buf chunk)))
      (os/proc-wait sp)
      (filter |(not (empty? $)) (string/split "\n" (string buf))))
    (def todo2 @[(p :pid)])
    (while (> (length todo2) 0)
      (def cur (array/pop todo2))
      (each k (kids-of cur)
        (def n (scan-number k))
        (when n
          (array/push victims n)
          (array/push todo2 n))))
    (t/ok (> (length victims) 1)
          (string "expected a multi-level tree, saw " (length victims)))
    (repl/kill-child-tree p)
    (ev/sleep 0.5)
    (def alive @[])
    (each v victims
      (def r (protect (os/execute ["/bin/sh" "-c" (string "kill -0 " v)] :p)))
      (when (and (r 0) (= 0 (r 1))) (array/push alive v)))
    (t/eq @[] alive "every descendant must die, not only the direct child")
    (protect (os/execute ["/bin/sh" "-c" "pkill -9 -f 'sleep 45'"] :p))))

(t/test "shell command yields to Ctrl+C, /quit and type-ahead (--shell and !)"
  (fn []
    (def tmp (string "/tmp/ontrop-shellint-e2e-" (os/time) "-" (math/floor (* 100000 (math/random)))))
    (u/ensure-dir tmp)
    (u/ensure-dir (string tmp "/mods"))
    (u/ensure-dir (string tmp "/sessions"))
    (def bin (if (os/stat "./build/ontrop" :mode)
               "./build/ontrop --provider mock --no-setup --safe"
               ".build/janet-1.43.1/build/janet src/main.janet --provider mock --no-setup --safe"))
    (def py
      (string
       "import os, pty, select, subprocess, sys, time, fcntl, termios, struct\n"
       "master, slave = pty.openpty()\n"
       "fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 40, 110, 0, 0))\n"
       "env = dict(os.environ); env['HOME'] = " (string/format "%q" tmp) "; env['ONTROP_NO_SETUP'] = '1'\n"
       "out = bytearray()\n"
       "def drain(d):\n"
       "    end = time.time() + d\n"
       "    while time.time() < end:\n"
       "        r, _, _ = select.select([master], [], [], 0.02)\n"
       "        if master in r:\n"
       "            try: c = os.read(master, 65536)\n"
       "            except OSError: return\n"
       "            if not c: return\n"
       "            out.extend(c)\n"
       "all_pids = set()\n"
       "def children(root):\n"
       "    # pgrep(1) directly, not via /bin/sh: on Linux /bin/sh keeps a child\n"
       "    # shell around, so a shell-based walk counts its own helper.\n"
       "    r = subprocess.run(['pgrep', '-P', str(root)], capture_output=True, text=True)\n"
       "    return [int(k) for k in r.stdout.split()]\n"
       "def snapshot():\n"
       "    seen, todo = set(), [os.getpid()]\n"
       "    while todo:\n"
       "        cur = todo.pop()\n"
       "        for k in children(cur):\n"
       "            if k not in seen and k != cur:\n"
       "                seen.add(k); todo.append(k)\n"
       "    return seen\n"
       "def run(mode, keys, wait):\n"
       "    global master, slave\n"
       "    master, slave = pty.openpty()\n"
       "    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 40, 110, 0, 0))\n"
       "    args = ['/bin/sh', '-c', " (string/format "%q" bin) " + (' --shell' if mode else '')]\n"
       "    p = subprocess.Popen(args, stdin=slave, stdout=slave, stderr=slave,\n"
       "                         env=env, cwd=" (string/format "%q" (os/cwd)) ", close_fds=True)\n"
       "    os.close(slave); drain(1.5)\n"
       "    for k in keys:\n"
       "        os.write(master, k); drain(wait)\n"
       "    # Remember the live subtree while it exists; after the quit it is\n"
       "    # either dead or reparented to PID 1 and unreachable from here.\n"
       "    all_pids.update(snapshot())\n"
       "    t0 = time.time()\n"
       "    if p.poll() is None:\n"
       "        try: os.write(master, b'/quit\\r')\n"
       "        except OSError: pass\n"
       "    while p.poll() is None and time.time() - t0 < 8: drain(0.05)\n"
       "    el = time.time() - t0\n"
       "    hung = p.poll() is None\n"
       "    if hung: p.kill()\n"
       "    drain(0.2); os.close(master)\n"
       "    return el, hung\n"
       "el0, h0 = run(False, [b'! echo hi\\r'], 0.6)             # plain command\n"
       "el4, h4 = run(True, [b'echo %d\\r' % i for i in range(6)], 0.35)\n"
       "el1, h1 = run(False, [b'! sleep 120\\r'], 0.6)          # /quit during '!'\n"
       "el2, h2 = run(False, [b'! sleep 120\\r', b'\\x03'], 0.6)  # Ctrl+C during '!'\n"
       "el3, h3 = run(True, [b'sleep 120\\r', b'\\x03'], 0.6)    # Ctrl+C in --shell\n"
       "print('PLAIN_BANG %.2f %s' % (el0, h0))\n"
       "print('SIX_CMDS %.2f %s' % (el4, h4))\n"
       "print('QUIT_SHELL %.2f %s' % (el1, h1))\n"
       "print('CTRLC_BANG %.2f %s' % (el2, h2))\n"
       "print('CTRLC_ESHELL %.2f %s' % (el3, h3))\n"
       "time.sleep(0.5)\n"
       "survivors = [k for k in all_pids\n"
       "             if subprocess.run(['kill', '-0', str(k)]).returncode == 0]\n"
       "print('SEEN', len(all_pids))\n"
       "print('LEFTOVER', len(survivors))\n"
       "sys.exit(0)\n"))
    (def py-path (string tmp "/shellint.py"))
    (u/write-file py-path py)
    (def proc (os/spawn ["python3" py-path] :p {:out :pipe :err :out}))
    (def buf @"")
    (while true
      (def chunk (protect (ev/read (proc :out) 4096 nil 60)))
      (if (or (not (chunk 0)) (nil? (chunk 1))) (break)
        (buffer/push-string buf (chunk 1))))
    (os/proc-wait proc)
    (def out (string buf))
    (defn field [tag]
      (def m (string/find (string tag " ") out))
      (if m (first (u/lines (string/slice out (+ m (length tag) 1)))) ""))
    # Each case must exit quickly and not hang.
    (each [tag label] [["PLAIN_BANG" "plain '! echo hi' then /quit"]
                       ["SIX_CMDS" "six --shell commands then /quit"]
                       ["QUIT_SHELL" "/quit during '!'"]
                       ["CTRLC_BANG" "Ctrl+C during '!'"]
                       ["CTRLC_ESHELL" "Ctrl+C during --shell command"]]
      (t/ok (string/find tag out) (string label ": case did not run"))
      (t/ok (nil? (string/find "True" (field tag))) (string label ": hung instead of exiting")))
    (def d0 (field "PLAIN_BANG")) (def d4 (field "SIX_CMDS"))
    (def d1 (field "QUIT_SHELL")) (def d2 (field "CTRLC_BANG")) (def d3 (field "CTRLC_ESHELL"))
    (defn num [s] (or (scan-number (first (string/split " " (string/trim s)))) 99))
    (t/ok (< (num d0) 5) (string "plain '!' took " d0))
    (t/ok (< (num d4) 5) (string "six commands took " d4))
    (t/ok (< (num d1) 5) (string "/quit during '!' took " d1))
    (t/ok (< (num d2) 5) (string "Ctrl+C during '!' took " d2))
    (t/ok (< (num d3) 5) (string "Ctrl+C in --shell took " d3))
    (def leftovers-seen (field "SEEN"))
    (t/ok (> (or (scan-number (string/trim (first (u/lines leftovers-seen)))) 0) 0)
          "the runs must have had live children to check")
    (def leftover (field "LEFTOVER"))
    (t/eq "0" leftover
          (string "no tool child may survive; survivors=" leftover
                  " cases: PLAIN=" d0 " SIX=" d4 " QUIT=" d1
                  " BANG=" d2 " ESHELL=" d3))
    (protect (os/execute ["/bin/rm" "-rf" tmp] :p))))

(t/run "e2e-repl")
