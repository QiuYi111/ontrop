# mods/repl/commands.janet -- slash commands as stateless reversible registrations.

(import ../../kernel/util :as u)
(import ../../kernel/json :as json)
(import ../../kernel/core :as core)
(import ../../kernel/mods :as mods)
(import ../../kernel/snapshot :as snap)
(import ../core/config :as config)
(import ../core/session :as session)
(import ../core/context :as context)
(import ../core/world-snap :as world-snap)
(import ./theme :as theme)

(defn- new-session-file [_ctx]
  (def dir (session/session-dir))
  (u/ensure-dir dir)
  (string dir "/" (u/uid "s_") ".janetl"))

(defn- busy? [ctx] ((ctx :state) :busy))

(defn- need-idle [ctx action]
  (when (busy? ctx) (error (string action " is not available while a turn is running")))
  true)

(defn- capture [cmd &opt timeout]
  (def p (os/spawn ["/bin/sh" "-c" cmd] :p {:out :pipe :err :out}))
  (def out @"")
  (while true
    (def chunk (protect (ev/read (p :out) 4096 nil (or timeout 20))))
    (if (or (not (chunk 0)) (nil? (chunk 1))) (break)
      (buffer/push-string out (chunk 1))))
  (os/proc-wait p)
  (string out))

(defn- bar [frac width]
  (def n (max 1 (min width (math/floor (* frac width)))))
  (string (theme/accent (string/repeat "█" n))
          (theme/rail (string/repeat "░" (- width n)))))

(defn- join [xs] (string/join xs "\n"))

(defn- help-text [ctx args]
  (def one (first args))
  (if one
    (do
      (def c (core/reg/get ctx :commands (string/replace-all "/" "" one)))
      (if c
        (string (theme/bold (string "/" (c :name)))
                (if (c :aliases)
                  (string "  " (theme/dim (string/join (map |(string "/" $) (c :aliases)) " ")))
                  "")
                "\n  " (or (c :summary) "")
                (if (c :usage) (string "\n  " (theme/dim (c :usage))) ""))
        (string "no such command: " one)))
    (do
      (def cmds (sort-by |($ :name) (filter |(not ($ :alias-of)) (core/reg/list ctx :commands))))
      (def out @[])
      (each [g title] [["time" "执行态时间旅行"]
                       ["evolve" "自进化 / 内核"]
                       ["context" "上下文 / 会话"]
                       ["agent" "工作区 / agent"]]
        (def cs (filter |(= g ($ :group)) cmds))
        (when (not (empty? cs))
          (array/push out "")
          (array/push out (theme/dim title))
          (each c cs
            (array/push out (string "  " (theme/accent (string "/" (c :name)))
                                    "  " (theme/dim (or (c :summary) "")))))))
      (array/push out "")
      (array/push out (theme/dim "前缀  / 命令   , 本地求值   ! shell   @ 文件补全"))
      (join out))))

(defn cmd-ctx [ctx args]
  (def budget (config/effective-context-budget (ctx :config) ctx))
  (def sys (context/system-prompt ctx))
  (def tools (json/encode (context/tool-specs-for ctx)))
  (def msgs (session/messages (ctx :session)))
  (def st (u/token-estimate sys))
  (def tt (u/token-estimate tools))
  (def ht (context/estimate msgs))
  (def total (context/current-tokens ctx))
  (join
   [(string "  " (bar (/ total budget) 28) "  "
            (theme/bold (string (theme/human-tokens total) "/" (theme/human-tokens budget)))
            (string/format "  %.0f%%" (* 100 (/ total budget))))
    (string "  system " (theme/human-tokens st)
            "   tools " (theme/human-tokens tt)
            "   history " (theme/human-tokens ht)
            "   messages " (length msgs))]))

(defn cmd-compact [ctx args]
  (need-idle ctx "/compact")
  (def r (protect (core/dispatch ctx :ctx/compact {:force true})))
  (if (r 0)
    (string "compacted; " (length (session/messages (ctx :session))) " messages remain")
    (string (theme/red "compact failed: ") (r 1))))

(defn cmd-expand [ctx args]
  (def outs (or ((ctx :state) :tool-outputs) @[]))
  (if (empty? outs)
    (theme/dim "no tool output in this session")
    (do
      (def id (or (scan-number (first args)) ((last outs) :id)))
      (def item (some |(when (= id ($ :id)) $) outs))
      (if item
        (string (theme/dim (string "[" (item :name) " #" (item :id) "]")) "\n" (item :content))
        (theme/dim (string "no output #" id))))))

(defn cmd-session [ctx args]
  (def s (ctx :session))
  (def usage (session/usage-totals s))
  (join
   [(string "  title   " (or (session/title s) "(unnamed)"))
    (string "  id      " (s :id))
    (string "  file    " (s :file))
    (string "  head    " (s :head) "  events " (length (s :events)))
    (string "  tokens  " (usage :in) " in / " (usage :out) " out  turns " (usage :turns))]))

(defn cmd-resume [ctx args]
  (need-idle ctx "/resume")
  (def cur (ctx :session))
  (def spec (string/join args " "))
  (if (empty? spec)
    @{:picker :sessions}
    (do
      (def path (session/resolve-session spec))
      (unless path (error (string "no session matches " spec)))
      (when (= path (cur :file)) (error "already in this session"))
      (def fresh (session/load-session path))
      (put ctx :session fresh)
      (when-let [outs ((ctx :state) :tool-outputs)] (array/clear outs))
      (def s (session/summary path))
      (string "resumed: " (theme/accent (s :title))
              "  " (theme/dim (string "(" (s :events) " events · " (s :turns) " turns)"))
              "\n  " path))))

(defn cmd-rename [ctx args]
  (def t (string/trim (string/join args " ")))
  (when (empty? t) (error "usage: /rename <title>"))
  (session/set-title! (ctx :session) t)
  (string "renamed session: " (theme/accent t)))

(defn cmd-new [ctx args]
  (def fresh (session/make-session {}))
  (put fresh :file (new-session-file ctx))
  (put ctx :session fresh)
  (session/append! fresh :meta {:key :cwd :value (os/cwd)})
  (session/save-session fresh)
  (string "new session " (fresh :id) " at " (fresh :file)))

(defn cmd-mods [ctx args]
  (def lines @[(string "scopes: " (string/join (map string (core/active-scopes)) ", "))])
  (def ms (mods/list-mods))
  (if (empty? ms)
    (array/push lines (theme/dim (string "  no saved mods in " (mods/mods-dir))))
    (each m ms
      (array/push lines
                  (string "  " (theme/accent (m :name))
                          (if (m :active) (theme/green "  *active*") "")
                          "  " (theme/dim (u/format-bytes (m :size)))))))
  (join lines))

(defn cmd-reload [ctx args]
  (need-idle ctx "/reload")
  (if-let [name (first args)]
    (do (mods/load-mod! ctx name) (string "reloaded mod " name))
    (do
      (mods/boot-load! ctx)
      (string "reloaded mods; tools: " (string/join (core/reg/keys ctx :tools) ", ")))))

(defn cmd-evolve [ctx args]
  (def path (first args))
  (unless path (error "usage: /evolve <mod-file.janet> [name]"))
  (def full (u/expand-home path))
  (def src (u/read-file full))
  (unless src (error (string "no such file " full)))
  (def base (last (string/split "/" full)))
  (def mname (or (get args 1)
                 (if (string/has-suffix? ".janet" base)
                   (string/slice base 0 (- (length base) 6))
                   base)))
  (def r (mods/save-mod! ctx mname src))
  (if (r :ok)
    (string (theme/green "loaded ") (r :name) "  " (theme/dim (r :path)))
    (string (theme/red "failed: ") (r :error))))

(defn cmd-rollback [ctx args]
  (def name (first args))
  (unless name (error "usage: /rollback <mod-name>"))
  (need-idle ctx "/rollback")
  (def r (mods/rollback-mod! ctx name))
  (string "rolled back " (r :rolled-back)
          (if (r :restored) (string " -> " (r :restored)) " (disabled)")))

(defn cmd-disable [ctx args]
  (def name (first args))
  (unless name (error "usage: /disable <mod-name>"))
  (need-idle ctx "/disable")
  (def r (mods/disable-mod! name))
  (string "disabled " (r :disabled)
          (if (r :path)
            (string "  " (theme/dim (string "-> " (r :path))))
            (theme/dim "  (unloaded live scope; no mod file found)"))))

(defn- token-counts [ctx]
  (var h 0)
  (eachp [_ v] (or (ctx :handlers) @{}) (+= h (length v)))
  (var r 0)
  (eachp [_ v] (or (ctx :registries) @{}) (+= r (length v)))
  @{:handlers h :registries r})

(defn cmd-eval-clear [ctx args]
  (need-idle ctx "/eval-clear")
  (def before (token-counts ctx))
  (core/dispose! :eval/rent)
  (def after (token-counts ctx))
  (string "cleared eval rentals"
          "  " (theme/dim (string "·  handlers " (before :handlers) " → " (after :handlers)
                                 "  ·  registries " (before :registries) " → " (after :registries)))
          "\n  " (theme/dim "mods, sessions and harness registrations are untouched")))

(defn cmd-diff [ctx args]
  (def cwd (or (u/get-in ctx [:config :cwd]) (os/cwd)))
  (def out (capture (string "cd " (u/sh-quote cwd)
                            " && git diff --stat && git status --short")))
  (if (empty? (string/trim out)) (theme/dim "clean working tree") out))

(defn cmd-copy [ctx args]
  (def msgs (session/messages (ctx :session)))
  (def last-a (some (fn [m] (when (= :assistant (m :role)) (m :content))) (reverse msgs)))
  (if (nil? last-a)
    (theme/dim "nothing to copy")
    (do
      (def tool-cmd
        (cond
          (u/shell-which "pbcopy") ["pbcopy"]
          (u/shell-which "wl-copy") ["wl-copy"]
          (u/shell-which "xclip") ["xclip" "-selection" "clipboard"]
          (u/shell-which "xsel") ["xsel" "--clipboard" "--input"]
          nil))
      (if tool-cmd
        (do
          (def p (os/spawn tool-cmd :p {:in :pipe}))
          (when (p :in)
            (ev/write (p :in) last-a)
            (ev/close (p :in)))
          (os/proc-wait p)
          (theme/dim "copied last assistant message"))
        (theme/dim "no clipboard utility found (pbcopy/wl-copy/xclip/xsel)")))))

(defn cmd-undo [ctx args]
  (need-idle ctx "/undo")
  (def s (ctx :session))
  (def users (filter |(= :user ($ :type)) (s :events)))
  (if (< (length users) 1)
    (theme/dim "nothing to undo")
    (do
      (def last-user (get users (dec (length users))))
      (def target (last-user :parent))
      (if (nil? target)
        (theme/dim "nothing to undo")
        (do
          (session/rewind s target)
          (string "rewound to event " target))))))

(defn cmd-steer [ctx args]
  (def text (string/join args " "))
  (if (empty? text) (error "usage: /steer <text>"))
  (array/push ((ctx :state) :steer) text)
  "queued steering message")

(defn cmd-cancel [ctx args]
  (put (ctx :state) :cancelled true)
  "cancel requested")

(defn cmd-tree [ctx args]
  (session/tree (ctx :session)))

(defn cmd-snap [ctx args]
  (def tag (first args))
  (put (ctx :state) :snap-armed (or tag true))
  (theme/dim (string "armed"
                     (if tag (string " [" tag "]") "")
                     ": next tool call will snapshot Mind (Fiber) + World (git tree)")))

(defn cmd-snapshots [ctx args]
  (def ss (snap/list-snapshots))
  (if (empty? ss)
    (theme/dim (string "no snapshots in " (snap/default-dir)))
    (join (map (fn [s]
                 (def w (world-snap/read-world (s :path)))
                 (string "  " (theme/accent (s :name))
                         "  " (theme/dim (string "mind " (u/format-bytes (s :size))
                                                 (if (and w (w :tree))
                                                   (string " · world " (string/slice (w :tree) 0 7))
                                                   "")))))
               ss))))

(defn- resolve-snap-path [spec]
  (def dir (snap/default-dir))
  (some (fn [cand] (when (= :file (os/stat cand :mode)) cand))
        @[spec
          (string dir "/" spec)
          (string dir "/" spec ".jimage")]))

(defn cmd-restore [ctx args]
  (need-idle ctx "/restore")
  (def spec (first args))
  (unless spec (error "usage: /restore <snapshot-name-or-path> [redirect...]"))
  (def path (resolve-snap-path spec))
  (unless path (error (string "no such snapshot: " spec)))
  (def shot (snap/load path {:builtins (u/get-in ctx [:state :builtins])}))

  # 1. Restore World (git write-tree) without touching real git index or HEAD
  (when-let [w (world-snap/restore-world! path)]
    (theme/line (string "  " (theme/green "◈ world restored ")
                        (theme/dim (string "tree " (string/slice (w :tree) 0 7)
                                           " · git index & HEAD untouched")))))

  # 2. Rewind active/persisted session to snapshot head so Branch A stays in /tree
  (def snap-head (or (shot :session-head) (u/get-in shot [:ctx :session :head])))
  (def snap-sid (or (shot :session-id) (u/get-in shot [:ctx :session :id])))
  (def orig-file (u/get-in shot [:ctx :session :file]))
  (cond
    (and (= (u/get-in ctx [:session :id]) snap-sid)
         snap-head
         (session/get-event (ctx :session) snap-head))
    (session/rewind (ctx :session) snap-head (string "restore " spec))

    (and orig-file (= :file (os/stat orig-file :mode)))
    (do
      (def loaded-sess (session/load-session orig-file))
      (put ctx :session loaded-sess)
      (when (and snap-head (session/get-event loaded-sess snap-head))
        (session/rewind loaded-sess snap-head (string "restore " spec))))

    (put ctx :session ((shot :ctx) :session)))

  # 3. Resume Mind (suspended Fiber) through live REPL UI, with optional redirect
  (def redirect (string/trim (string/join (slice args 1) " ")))
  (def has-redirect (not (empty? redirect)))
  (def pend (shot :pending))
  (theme/line (string "  " (theme/green "◈ mind resumed ")
                      (theme/accent spec)
                      (theme/dim (string " · fiber at " (if (tuple? pend) (string (pend 0)) ":none")
                                         (if has-redirect " (redirected)" "")))))

  (def resume-opts @{:live-ctx ctx})
  (core/dispose! :restore/redirect-guard)
  (when has-redirect
    (if (and (tuple? pend) (= :tool/exec (pend 0)))
      (do
        (put resume-opts :value
             {:content (string "[Time-travel redirect from user — do NOT perform the previous tool call] " redirect)
              :is-error true})
        (core/scope :restore/redirect-guard
          (var pivoted false)
          (core/intercept ctx :llm/complete
                          (fn [payload next _c]
                            (set pivoted true)
                            (next payload)))
          (core/intercept ctx :tool/exec
                          (fn [payload next _c]
                            (if pivoted
                              (next payload)
                              {:content "[Skipped sibling tool call due to user redirect]"
                               :is-error true})))))
      (array/push ((ctx :state) :steer) redirect)))

  (def res
    (try
      (snap/resume shot resume-opts)
      ([e f]
       (core/dispose! :restore/redirect-guard)
       (when (core/handled? ctx :ui/end-stream)
         (core/dispatch ctx :ui/end-stream @{}))
       (error e))))
  (core/dispose! :restore/redirect-guard)
  (when (core/handled? ctx :ui/end-stream)
    (core/dispatch ctx :ui/end-stream @{}))
  (theme/dim (string "· restored " spec " · " (or (and (table? res) (res :steps)) 0) " steps")))

(defn cmd-rewind [ctx args]
  (def id (scan-number (first args)))
  (unless id (error "usage: /rewind <event-id>"))
  (def ev (session/rewind (ctx :session) id))
  (string "rewound to " id " (marker " (ev :id) ")"))

(defn cmd-fork [ctx args]
  (def id (some scan-number args))
  (def ev (session/fork (ctx :session) id (string/join (slice args 1) " ")))
  (string "forked after " (or id "head") " (marker " (ev :id) ")"))

(defn cmd-model [ctx args]
  (def cfg (ctx :config))
  (when-let [m (first args)] (put cfg :model m))
  (string "model: " (theme/accent (cfg :model)) "  provider: " (cfg :provider)))

(defn cmd-sessions [ctx args]
  (def lst (session/list-sessions))
  (if (empty? lst)
    (string "no sessions in " (session/session-dir))
    (string/join
     (map (fn [s]
            (def r (protect (session/summary (s :path))))
            (if (r 0)
              (let [sum (r 1)]
                (string "  " (theme/accent (sum :title))
                        "  " (theme/dim (s :name))
                        "  " (theme/dim (u/ago (s :mtime)))
                        "  " (theme/dim (string (sum :events) " events"))))
              (string "  " (s :name) "  " (u/ago (s :mtime)))))
          (slice lst 0 (min 10 (length lst))))
     "\n")))

(defn cmd-effort [ctx args]
  (def cfg (ctx :config))
  (def level (first args))
  (if level
    (do
      (def k (keyword level))
      (unless (some |(= k $) @[:off :low :medium :high :max])
        (error "effort must be off, low, medium, high or max"))
      (put cfg :effort k)
      (def cur (config/load-file))
      (put cur :effort k)
      (config/save-file cur)
      (string "effort: " (theme/accent (string k)) "  (saved)"))
    (string "effort: " (theme/accent (string (or (config/effective-effort cfg) :provider-default)))
            "  max-tokens: " (config/effective-max-tokens cfg ctx))))

(defn builtins []
  @[{:name "tree" :group "time" :summary "会话树与当前分支" :run cmd-tree}
    {:name "snap" :aliases ["snapshot"] :group "time"
     :summary "下一次 effect 前 marshal 挂起中的执行态" :usage "/snap [tag]"
     :run cmd-snap}
    {:name "snapshots" :group "time" :summary "列出已保存的执行态快照" :run cmd-snapshots}
    {:name "restore" :group "time" :summary "恢复 Mind+World 快照并可带转向指令分叉"
     :usage "/restore <name-or-path> [redirect...]" :run cmd-restore}
    {:name "rewind" :group "time" :summary "从指定事件继续（追加式回退）"
     :usage "/rewind <event-id>" :run cmd-rewind}
    {:name "fork" :group "time" :summary "在指定事件后分叉会话"
     :usage "/fork [event-id] [label]" :run cmd-fork}

    {:name "mods" :aliases ["plugins"] :group "evolve" :summary "列出已激活作用域与 ~/.ontrop/mods/" :run cmd-mods}
    {:name "reload" :group "evolve" :summary "热重载用户 mods" :usage "/reload [name]" :run cmd-reload}
    {:name "evolve" :group "evolve" :summary "保存并热加载一个 mod 文件"
     :usage "/evolve <mod-file.janet> [name]" :run cmd-evolve}
    {:name "rollback" :group "evolve" :summary "回退 mod 到上一个版本（无历史时禁用）"
     :usage "/rollback <mod-name>" :run cmd-rollback}
    {:name "disable" :group "evolve" :summary "一键停用并卸载一个 mod（无需逐级回滚）"
     :usage "/disable <mod-name>" :run cmd-disable}
    {:name "eval-clear" :aliases ["clear-eval"] :group "evolve"
     :summary "撤掉 ,expr 与 eval 留下的注册（不用重启）"
     :usage "/eval-clear" :run cmd-eval-clear}

    {:name "ctx" :aliases ["context"] :group "context" :summary "上下文构成与预算" :run cmd-ctx}
    {:name "compact" :group "context" :summary "强制压缩上下文（模型摘要）" :run cmd-compact}
    {:name "model" :group "context" :summary "查看或切换模型" :usage "/model [name]" :run cmd-model}
    {:name "effort" :group "context" :summary "查看或设置推理强度（off/low/medium/high/max）"
     :usage "/effort [level]" :run cmd-effort}
    {:name "sessions" :group "context" :summary "最近会话；用 ontrop --resume <id> 接上"
     :run cmd-sessions}
    {:name "expand" :group "context" :summary "展开最近折叠的工具输出"
     :usage "/expand [n]" :run cmd-expand}
    {:name "session" :group "context" :summary "当前会话信息" :run cmd-session}
    {:name "resume" :group "context" :summary "接续一个历史会话（无参数打开选择器）"
     :usage "/resume [id|title|path]" :run cmd-resume}
    {:name "rename" :group "context" :summary "给当前会话起名"
     :usage "/rename <title>" :run cmd-rename}
    {:name "new" :group "context" :summary "新建会话" :run cmd-new}

    {:name "tools" :group "agent" :summary "列出可用工具"
     :run (fn [ctx args] (string/join (core/reg/keys ctx :tools) "  "))}
    {:name "steer" :group "agent" :summary "向运行中的 turn 注入消息"
     :usage "/steer <text>" :run cmd-steer}
    {:name "cancel" :group "agent" :summary "停止当前 turn" :run cmd-cancel}
    {:name "diff" :group "agent" :summary "工作区改动摘要" :run cmd-diff}
    {:name "copy" :group "agent" :summary "复制最后一条回复到剪贴板" :run cmd-copy}
    {:name "undo" :group "agent" :summary "回退到上一个 turn 之前" :run cmd-undo}
    {:name "help" :group "agent" :summary "命令列表 / 单条帮助" :usage "/help [command]"
     :run help-text}
    {:name "quit" :aliases ["q" "exit"] :group "agent" :summary "退出"
     :run (fn [ctx args] :quit)}])

(defn- reg-cmd! [ctx c]
  (def name (c :name))
  (core/reg/add! ctx :commands (merge c {:name name}) name)
  (each a (or (c :aliases) @[])
    (core/reg/add! ctx :commands (merge c {:name name :alias-of name}) a)))

(defn init! [ctx]
  (def read-only? (u/get-in ctx [:state :no-evolve]))
  (each c (builtins)
    (unless (and read-only? (some |(= (c :name) $) @["evolve" "rollback" "disable"]))
      (reg-cmd! ctx c)))
  nil)
