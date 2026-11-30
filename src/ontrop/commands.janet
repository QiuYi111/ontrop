# commands.janet -- slash commands as reversible, plugin-owned registrations.
#
# Nothing here is wired into the REPL: plugins call `h/register-command!` and
# the REPL only knows how to look up a name. Unmount the plugin and its
# commands (and completions) disappear with it -- the same LIFO contract as
# tools and effect handlers.

(import ./util :as u)
(import ./json :as json)
(import ./harness :as h)
(import ./session :as session)
(import ./context :as context)
(import ./evolve :as evolve)
(import ./theme :as theme)
(import ../plugins/core :as core)
(import ../plugins/evolution :as evolution)

(defn- sess [ctx] (ctx :session))

(defn- new-session-file []
  (def dir (session/session-dir))
  (u/ensure-dir dir)
  (string dir "/" (u/uid "s_") ".janetl"))
(defn- busy? [ctx] (ctx :state :busy))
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
      (def c (h/command ctx (string/replace-all "/" "" one)))
      (if c
        (string (theme/bold (string "/" (c :name)))
                (if (c :aliases)
                  (string "  " (theme/dim (string/join (map |(string "/" $) (c :aliases)) " ")))
                  "")
                "\n  " (or (c :summary) "")
                (if (c :usage) (string "\n  " (theme/dim (c :usage))) ""))
        (string "no such command: " one)))
    (do
      (def out @[])
      (each [g title] [["time" "执行态时间旅行"]
                       ["evolve" "自进化 / 内核"]
                       ["context" "上下文 / 会话"]
                       ["agent" "工作区 / agent"]]
        (def cs (filter |(= g ($ :group)) (h/commands ctx)))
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
  (def budget (or ((ctx :config) :context-budget) 96000))
  (def sys (context/system-prompt ctx))
  (def tools (json/encode (h/tool-specs ctx)))
  (def msgs (session/messages (ctx :session)))
  (def st (u/token-estimate sys))
  (def tt (u/token-estimate tools))
  (def ht (context/estimate msgs))
  (def total (+ st tt ht))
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
  (def cfg (ctx :config))
  (def old (cfg :context-budget))
  (put cfg :context-budget 1)
  (def r (protect (h/dispatch ctx :ctx/compact @{})))
  (put cfg :context-budget old)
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
   [(string "  id      " (s :id))
    (string "  file    " (s :file))
    (string "  head    " (s :head) "  events " (length (s :events)))
    (string "  tokens  " (usage :in) " in / " (usage :out) " out  turns " (usage :turns))]))

(defn cmd-new [ctx args]
  (def fresh (session/make-session {}))
  (put fresh :file (new-session-file))
  (put ctx :session fresh)
  (when-let [a (ctx :state :agent)] (put a :session fresh))
  (session/append! fresh :meta {:key :cwd :value (os/cwd)})
  (session/save-session fresh)
  (string "new session " (fresh :id) " at " (fresh :file)))

(defn cmd-plugin-list [ctx args]
  (join
   (map (fn [p]
          (string "  " (theme/accent (string (p :name)))
                  "  v" (p :version) "  " (theme/dim (or (p :hash) ""))))
        (h/plugin-list ctx))))

(defn cmd-reload [ctx args]
  (need-idle ctx "/reload")
  (h/remount ctx core/plugin)
  (h/remount ctx evolution/plugin)
  (string "reloaded core + evolution; tools: " (string/join (h/tool-names ctx) ", ")))

(defn cmd-evolve [ctx args]
  (def path (first args))
  (unless path (error "usage: /evolve <plugin-file.janet>"))
  (def r (evolve/evolve-file! ctx (u/expand-home path)))
  (if (r :rejected)
    (string (theme/red "rejected")
            "\n" (string/join (u/get-in r [:evidence :reasons] @[]) "\n"))
    (string (theme/green "admitted ")
            (u/get-in r [:entry :hash])
            "  parent " (or (u/get-in r [:entry :parent]) "-"))))

(defn cmd-lineage [ctx args]
  (def es (evolve/lineage-list))
  (if (empty? es)
    (theme/dim "empty lineage")
    (join
     (map (fn [e]
            (string "  " (theme/accent (string (e :hash))) "  "
                    (string (e :name)) " v" (e :version) "  "
                    (if (= :admitted (e :verdict))
                      (theme/green "admitted")
                      (theme/red (string (e :verdict))))
                    "  " (e :passed) "/" (e :total)
                    (if (e :parent) (string "  parent " (e :parent)) "")))
          es))))

(defn cmd-rollback [ctx args]
  (def id (first args))
  (unless id (error "usage: /rollback <hash|name>"))
  (need-idle ctx "/rollback")
  (def r (evolve/rollback! ctx id))
  (string "rolled back to " (r :rolled-back) " (" (r :plugin) ")"))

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
      (def p (os/spawn ["pbcopy"] :p {:in :pipe}))
      (when (p :in)
        (ev/write (p :in) last-a)
        (ev/close (p :in)))
      (os/proc-wait p)
      (theme/dim "copied last assistant message"))))

(defn cmd-undo [ctx args]
  (need-idle ctx "/undo")
  (def sess (ctx :session))
  (def users (filter |(= :user ($ :type)) (sess :events)))
  (if (< (length users) 1)
    (theme/dim "nothing to undo")
    (do
      (def last-user (get users (dec (length users))))
      (def target (or (last-user :parent) 0))
      (session/rewind (sess ctx) target)
      (string "rewound to event " target))))

(defn cmd-steer [ctx args]
  (def text (string/join args " "))
  (if (empty? text) (error "usage: /steer <text>"))
  (array/push ((ctx :state) :steer) text)
  "queued steering message")

(defn cmd-cancel [ctx args]
  (put (ctx :state) :cancelled true)
  "cancel requested")

(defn cmd-tree [ctx args] (session/tree (ctx :session)))

(defn cmd-snap [ctx args]
  (put (ctx :state) :snap-armed (or (first args) true))
  (theme/dim "armed: the next tool call will be marshaled to ~/.ontrop/snapshots"))

(defn cmd-rewind [ctx args]
  (def id (scan-number (first args)))
  (unless id (error "usage: /rewind <event-id>"))
  (def ev (session/rewind (sess ctx) id))
  (string "rewound to " id " (marker " (ev :id) ")"))

(defn cmd-fork [ctx args]
  (def id (some scan-number args))
  (def ev (session/fork (sess ctx) id (string/join (slice args 1) " ")))
  (string "forked after " (or id "head") " (marker " (ev :id) ")"))

(defn cmd-model [ctx args]
  (def cfg (ctx :config))
  (when-let [m (first args)] (put cfg :model m))
  (string "model: " (theme/accent (cfg :model)) "  provider: " (cfg :provider)))

(defn builtins []
  @[{:name "tree" :group "time" :summary "会话树与当前分支" :run cmd-tree}
    {:name "snap" :aliases ["snapshot"] :group "time"
     :summary "下一次 effect 前 marshal 挂起中的执行态" :usage "/snap [tag]"
     :run cmd-snap}
    {:name "rewind" :group "time" :summary "从指定事件继续（追加式回退）"
     :usage "/rewind <event-id>" :run cmd-rewind}
    {:name "fork" :group "time" :summary "在指定事件后分叉会话"
     :usage "/fork [event-id] [label]" :run cmd-fork}

    {:name "plugins" :group "evolve" :summary "列出已挂载插件" :run cmd-plugin-list}
    {:name "reload" :group "evolve" :summary "热重载 core/evolution（LIFO 回卷旧注册）"
     :usage "/reload" :run cmd-reload}
    {:name "evolve" :group "evolve" :summary "准入并提交一个候选插件文件"
     :usage "/evolve <plugin-file.janet>" :run cmd-evolve}
    {:name "lineage" :group "evolve" :summary "进化谱系与回放得分" :run cmd-lineage}
    {:name "rollback" :group "evolve" :summary "热切换到谱系中的某个版本"
     :usage "/rollback <hash|name>" :run cmd-rollback}

    {:name "ctx" :aliases ["context"] :group "context" :summary "上下文构成与预算" :run cmd-ctx}
    {:name "compact" :group "context" :summary "强制压缩上下文（模型摘要）" :run cmd-compact}
    {:name "model" :group "context" :summary "查看或切换模型" :usage "/model [name]" :run cmd-model}
    {:name "expand" :group "context" :summary "展开最近折叠的工具输出"
     :usage "/expand [n]" :run cmd-expand}
    {:name "session" :group "context" :summary "当前会话信息" :run cmd-session}
    {:name "new" :group "context" :summary "新建会话" :run cmd-new}

    {:name "tools" :group "agent" :summary "列出可用工具"
     :run (fn [ctx args] (string/join (h/tool-names ctx) "  "))}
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

(defn register-builtins! [ctx]
  (each c (builtins) (h/register-command! ctx c))
  nil)
