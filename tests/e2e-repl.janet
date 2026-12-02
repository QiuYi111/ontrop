# tests/e2e-repl.janet -- persistent ,expr env, live defun hot-swap, scope disposal, /undo, /resume, decoder.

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
    # Does NOT pollute LLM :tools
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
    (def ed (editor/make-editor {:silent true}))
    (editor/handle! ed (pasted 0))
    (t/eq "line1\nline2" (editor/value ed))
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
    # Strip ANSI before matching: themed output interleaves SGR codes between
    # fragments (e.g. "=> " and the value are separate theme calls), so plain
    # string/find on the raw stream is a false negative.
    (def out (driver/strip-ansi (string buf)))
    (t/eq 0 rc)
    (t/ok (string/find "Janet-native self-evolving agent" out))
    (t/ok (string/find "=> 42" out))
    (t/ok (string/find "verbose tool output on" out))
    (t/ok (string/find "verbose tool output off" out))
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

        # Wire lightweight :repl/state :handlers like run-repl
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

        # 1. Bare shell command + stateful cd + export run locally without LLM
        (core/dispatch ctx :repl/submit {:text "echo hi-eshell"})
        (core/dispatch ctx :repl/submit {:text "cd sub"})
        (t/eq (os/realpath sub) (os/realpath (os/cwd)))
        (core/dispatch ctx :repl/submit {:text "export MY_ESHELL_VAR=ok-42"})
        (t/eq "ok-42" (os/getenv "MY_ESHELL_VAR"))
        (t/eq 0 llm-calls)

        # 2. Shell ring buffer is injected into dynamic system prompt
        (def sys (context/system-prompt ctx))
        (t/ok (string/find "echo hi-eshell" sys))
        (t/ok (string/find "hi-eshell" sys))

        # 3. Natural language and `# ...` route to LLM (even if starting with a shell command)
        (def chat-res (core/dispatch ctx :repl/submit {:text "刚才输出了啥？"}))
        (t/eq 1 llm-calls)
        (t/eq "saw hi-eshell" (chat-res :content))
        (core/dispatch ctx :repl/submit {:text "# echo 为什么"})
        (t/eq 2 llm-calls)

        # 4. /disable removes shell-first cleanly
        (mods/disable-mod! "shell-first")
        (t/eq nil (core/reg/get ctx :commands "shell"))
        (t/eq nil (string/find "sh work" (prompt-line/render ctx)))

        # 5. --shell (:shell true) loads embedded mods/optional/shell-first.janet directly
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

(t/run "e2e-repl")
