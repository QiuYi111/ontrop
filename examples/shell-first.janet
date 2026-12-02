# examples/shell-first.janet -- AI-native Eshell mod for ontrop.
#
# Usage:
#   ontrop evolve examples/shell-first.janet
#   or in REPL: /evolve examples/shell-first.janet

(def- shell-builtins
  @["pwd" "echo" "true" "false" "type" "umask" "ulimit" "clear" "cd" "export" "unset"])

(defn- short-cwd []
  (def cwd (os/cwd))
  (def home (or (os/getenv "HOME") ""))
  (cond
    (= cwd home) "~"
    (and (not (empty? home)) (string/has-prefix? (string home "/") cwd))
    (let [rest (string/slice cwd (inc (length home)))
          parts (string/split "/" rest)]
      (if (> (length parts) 2)
        (string "~/" (last parts))
        (string "~/" rest)))
    (last (string/split "/" cwd))))

(defn- git-branch []
  (when-let [head (u/read-file (string (os/cwd) "/.git/HEAD"))]
    (def t (string/trim head))
    (if (string/has-prefix? "ref: refs/heads/" t)
      (string/slice t 16)
      (u/one-line t 10))))

(defn- executable-in-path? [cmd]
  (when (and cmd (not (empty? cmd)))
    (if (string/find "/" cmd)
      (let [st (os/stat (u/expand-home cmd))]
        (and st (= :file (st :mode)) (string/find "x" (or (st :permissions) ""))))
      (some (fn [dir]
              (when (not (empty? dir))
                (def st (os/stat (string dir "/" cmd)))
                (and st (= :file (st :mode)) (string/find "x" (or (st :permissions) "")))))
            (string/split ":" (or (os/getenv "PATH") "/usr/bin:/bin"))))))

(defn- first-cmd-token [s]
  (def toks (filter |(not (empty? $)) (string/split " " s)))
  (var idx 0)
  (while (and (< idx (length toks))
              (string/find "=" (toks idx))
              (not (string/has-prefix? "=" (toks idx))))
    (++ idx))
  (get toks idx))

(defn- shell-like? [s]
  (cond
    (or (string/has-suffix? "?" s) (string/has-suffix? "？" s)) false
    (or (string/has-prefix? "./" s)
        (string/has-prefix? "/" s)
        (string/has-prefix? "~/" s)
        (string/find "|" s)
        (string/find "&&" s)
        (string/find "||" s)
        (string/find ";" s)
        (string/find "$(" s)
        (string/find ">" s)) true
    (let [w0 (first-cmd-token s)]
      (or (some |(= w0 $) shell-builtins)
          (truthy? (executable-in-path? w0))))))

(defn- push-ring! [st entry]
  (def ring (or (st :shell-first/ring) (do (def r @[]) (put st :shell-first/ring r) r)))
  (array/push ring entry)
  (while (> (length ring) 12) (array/remove ring 0)))

(defn- print-msg! [c msg]
  (if (core/handled? c :repl/print)
    (dispatch c :repl/print {:text msg})
    (print msg)))

(defn- run-shell! [c cmd]
  (def res
    (if (core/handled? c :repl/shell)
      (dispatch c :repl/shell {:cmd cmd :quiet-record true :show-exit true})
      {:code 0 :out "" :cmd cmd}))
  (push-ring! (c :state)
              {:cwd (os/cwd) :cmd cmd :code (or (res :code) 0)
               :out (u/truncate (or (res :out) "") 1500)})
  res)

(defn- handle-builtin! [c s]
  (def st (c :state))
  (cond
    (or (= s "cd") (string/has-prefix? "cd " s))
    (let [arg (string/trim (string/slice s 2))
          cur (os/cwd)
          target (cond
                   (empty? arg) (or (os/getenv "HOME") cur)
                   (= arg "-") (or (st :shell-first/oldpwd) cur)
                   (u/expand-home arg))
          ok (protect (os/cd target))]
      (if (ok 0)
        (do
          (put st :shell-first/oldpwd cur)
          (put (c :config) :cwd (os/cwd))
          (push-ring! st {:cwd (os/cwd) :cmd s :code 0 :out ""}))
        (do
          (print-msg! c (string "! cd: " (ok 1)))
          (push-ring! st {:cwd cur :cmd s :code 1 :out (string (ok 1))})))
      true)

    (string/has-prefix? "export " s)
    (let [rest (string/trim (string/slice s 7))
          eq (string/find "=" rest)]
      (if eq
        (do
          (os/setenv (string/trim (string/slice rest 0 eq))
                     (string/slice rest (inc eq)))
          (push-ring! st {:cwd (os/cwd) :cmd s :code 0 :out ""}))
        (print-msg! c "! usage: export KEY=VALUE"))
      true)

    (string/has-prefix? "unset " s)
    (do
      (os/setenv (string/trim (string/slice s 6)) nil)
      (push-ring! st {:cwd (os/cwd) :cmd s :code 0 :out ""})
      true)

    false))

(put (ctx :state) :shell-first/on true)
(unless ((ctx :state) :shell-first/ring)
  (put (ctx :state) :shell-first/ring @[]))

(add-segment! ctx :shell-cwd
              (fn [c _]
                (when ((c :state) :shell-first/on)
                  (def br (git-branch))
                  (string "\e[36msh " (short-cwd)
                          (if br (string " (" br ")") "")
                          "\e[0m")))
              20)

(reg/add! ctx :prompt/sections
          {:name :shell-ring :layer :dynamic :order 85
           :fn (fn [c]
                 (def ring (or (u/get-in c [:state :shell-first/ring]) @[]))
                 (when (not (empty? ring))
                   (def lines @["Recent shell activity (shared Eshell context):"])
                   (each item ring
                     (array/push lines
                                 (string "$ " (item :cmd)
                                         (if (not= 0 (or (item :code) 0))
                                           (string "  [exit " (item :code) "]") "")))
                     (when (and (item :out) (not (empty? (string/trim (item :out)))))
                       (array/push lines (string/trim (item :out)))))
                   (string/join lines "\n")))}
          :shell-ring)

(intercept ctx :ui/banner
           (fn [payload next c]
             (if ((c :state) :shell-first/on)
               (do
                 (print-msg! c (string "\e[1;32montrop\e[0m\e[38;2;108;112;134m · AI Eshell (shell-first)\e[0m"))
                 (print-msg! c "\e[38;2;108;112;134m  /help 命令   ,expr 求值   # word   @补全   ^O 展开\e[0m"))
               (next payload))))

(intercept ctx :repl/submit
           (fn [payload next c]
             (def s (string/trim (or (payload :text) "")))
             (cond
               (not ((c :state) :shell-first/on)) (next payload)
               (or (empty? s) (= (in s 0) 0x2f) (= (in s 0) 0x2c)) (next payload)
               (= (in s 0) 0x21) (run-shell! c (string/trim (string/slice s 1)))
               (or (= (in s 0) 0x23) (= (in s 0) 0x3f))
               (next {:text (string/trim (string/slice s 1))})
               (handle-builtin! c s) nil
               (shell-like? s) (run-shell! c s)
               (next payload))))

(add-command! ctx
              {:name "shell" :aliases ["sh"] :group "agent"
               :summary "切换 shell-first（AI 版 Eshell）模式"
               :usage "/shell"
               :run (fn [c _]
                      (def on (not ((c :state) :shell-first/on)))
                      (put (c :state) :shell-first/on on)
                      (string "shell-first mode: " (if on "ON (shell-first)" "OFF (chat-first)")))})

(on-dispose! (fn [] (put (ctx :state) :shell-first/on nil)))
