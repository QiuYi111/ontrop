# ontrop 架构

本文档描述 ontrop 的内部契约。README 面向使用者，这里面向修改者。

## 0. 一句话

Agent 的一轮对话是一个**挂起在 yield 上的 Fiber**；它只发出
`[:effect tag payload]`，由一张可变的上下文表（harness）里的拦截器链解释。
所有能力都是可逆挂载的插件；执行态可以 `marshal` 成快照后在任意 effect 边界分叉。

## 1. 模块图

```
                        ┌──────────────────────────────┐
  REPL/print/JSON/web   │ src/ontrop/ui.janet          │
   ────────────────────►│ (增量文本、工具行、状态)       │
                        └──────────────┬───────────────┘
                                       │ ctx :ui
┌──────────────┐   emit   ┌────────────▼────────────┐  mount/unmount
│ loop.janet   │─────────►│ effects.janet           │◄──────────────┐
│ 只认识 tag    │  yield   │ 调度：resume + dispatch │               │
└──────────────┘          └────────────┬────────────┘               │
                                       │ handler chain              │
                        ┌──────────────▼───────────────┐   ┌─────────┴────────┐
                        │ plugins/core.janet           │   │ plugins/evolution│
                        │ 6 effects + 6 tools          │   │ evolve/lineage/  │
                        └───┬───────┬────────┬─────────┘   │ rollback 工具    │
                            │       │        │             └─────────┬────────┘
                  ┌─────────▼─┐ ┌───▼────┐ ┌─▼──────────┐           │
                  │ session   │ │ llm    │ │ tools      │◄──────────┘
                  │ 事件日志   │ │ SSE    │ │ read/write │
                  └───────────┘ └───┬────┘ │ edit/bash  │
                                    │      │ grep/eval  │
                              curl (TLS)   └─────┬──────┘
                                                 │
                                          ┌──────▼──────┐
                                          │ sandbox     │
                                          │ make-env +  │
                                          │ compile     │
                                          └─────────────┘
```

`agent.janet` 是组装层：建 ctx、挂 core/evolution、建 session、暴露
run/steer/cancel/fork/snapshot。`main.janet` 只做 CLI 与输入路由。
`web.janet` 是一个前端适配器：把 `ui` 的 JSON 事件广播成 SSE，把 POST 请求翻译成
同一组 SDK 调用。它不碰 loop、不碰 provider。

## 2. Harness（微 Cordis）

`harness/make-harness` 返回：

```janet
@{:id "h_..."
  :plugins @{}          # name -> {:name :version :deps :source :hash :cleanups @[...]}
  :order @[]            # 挂载顺序，unmount 逆序
  :handlers @{}         # tag -> @[handler ...]（最外层在前）
  :tools @{}            # "read" -> {:name :description :parameters :fn}
  :services @{}         # 任意命名服务
  :config @{}           # 合并后的配置
  :state @{}            # 可变运行时标志（steer 队列、cancel、mock 游标）
  :session ...          # 会话表
  :ui ...               # UI 回调表
  :meta @{...}}
```

### 2.1 handler 链

所有 handler 形如 `(fn [payload next ctx] ...)`。

- `handle` 追加到尾部：终端处理器，不调用 `next`（也可以调用以提供默认值）。
- `intercept` 插到头部：拦截器，`next` 继续链。**最后注册的最外层**。
- 链耗尽仍未返回 → `error "effect ... reached the end of its chain"`。

`dispatch` 用闭包递归实现洋葱模型，不分配中间数组：

```janet
(defn dispatch [ctx tag payload]
  (def handlers (get (ctx :handlers) tag))
  (defn step [i p]
    (if (>= i (length handlers))
      (error "chain exhausted")
      ((handlers i) p (fn [p2] (step (inc i) p2)) ctx)))
  (step 0 payload))
```

### 2.2 挂载的可逆性

`mount` 创建一个 `cleanups` 数组，并 `(with-dyns [:ontrop/collector cleanups] ...)`
运行 `setup`。`add-tool` / `handle` / `intercept` / `provide` 都会
`on-cleanup!` 登记撤销函数。`unmount` 逆序执行，每个都 `protect`；
setup 失败时当场回卷并抛出，不留半挂载状态。

### 2.3 作用域

`clone-harness` 生成子 harness：`plugins/handlers/tools` 浅拷贝（函数共享），
`services/config/state` 通过原型链继承。候选 harness 因此可以挂载、评估、
丢弃而不碰生产状态。

## 3. Effects 与调度器

```janet
(defn emit [tag payload] (yield [:effect tag payload]))
```

`effects/run-fiber`：

1. `resume` fiber；
2. 若 status 为 `:pending` 且值是 `[:effect tag payload]`：
   - 调 `on-effect`（快照钩子，此时 fiber 正好挂起）；
   - `harness/dispatch` 得到结果；
   - `resume` 携带结果继续；
3. status `:dead` 返回最终值；其他状态报错；effect 数超过 `:budget` 报错。

为什么不是 `signal`：Janet user signal 不可恢复（`cannot resume fiber with
status :user0`）；`yield` 是可恢复的一次性 continuation，语义等价且可以 marshal。
详见 `tests/test-effects.janet`。

### 3.1 Steer

UI 把运行中键入的行放进 `(ctx :state :steer)`。loop 每轮开始
`(emit :steer/poll)`，core handler 清空队列返回消息，loop 以 user 事件追加。
因此 steer 只在 effect 边界生效（安全点），不需要线程、不需要中断 fiber。

### 3.2 取消

UI 置 `(ctx :state :cancelled) true`；loop 在下一轮顶部退出，`stopped :cancelled`。

## 4. Session 事件日志

一行一个 S-表达式（JDN），append-only.

```janet
{:id 7 :parent 6 :ts 1796045xxx :type :user :content "..."}
{:id 8 :parent 7 :type :assistant :content "..." :tool-calls @[...] :usage {:in 12 :out 3}}
{:id 9 :parent 8 :type :tool :call-id "c1" :name "read" :content "..." :is-error false}
{:id 10 :parent 9 :type :compaction :summary "..." :covers 8}
{:id 11 :parent 10 :type :fork :from 4 :label "alt"}
{:id 12 :parent 11 :type :restore :from 4}
{:id 13 :parent 12 :type :evolution :plugin :wordcount :hash "..." :verdict :admitted}
```

- `messages` 从 head 沿 `:parent` 回溯；遇到 `:fork`/`:restore` 跳到 `:from`。
- 分支是**追加**的标记，历史永不重写；`tree` 渲染所有事件并给当前路径加 `*`。
- 压缩事件覆盖 `:covers` 之前的一切，折叠成一条 system 消息。

## 5. 模型客户端

`llm/complete` 统一抽象，返回：

```janet
@{:content "..." :tool-calls @[@{:id :name :arguments}] 
  :usage @{:in 42 :out 7} :stop-reason :tool_calls :provider :openai :model "..."}
```

- OpenAI 兼容：`POST {base}/chat/completions`，SSE，`tool_calls` 按 index 累积
  `arguments` 字符串后 JSON 解析；`stream_options.include_usage` 拿 token。
- Anthropic：`POST {base}/v1/messages`，SSE，`tool_use` 的 `input_json_delta`
  累积；system 消息被拆出作为顶层 `system`。
- mock：脚本数组，元素可以是表，也可以是 `(fn [opts] ...)` —— 便于场景断言
  系统提示/消息内容。`on-delta` 按 32 字节切片推送。
- echo：完全离线的回显，用于无 key 冒烟。

传输：请求体写临时文件，`curl -sS -N --max-time ... --data-binary @file`，
stdout 用 `ev/read` 增量读取、按行喂给 SSE 解析器。错误时读取 body 并尽力
提取 `error.message`。

## 6. 工具

签名统一 `(fn [args ctx] -> string | {:content :is-error})`；参数经
`util/keywordize` 归一化（JSON 对象是字符串键）。

| 工具 | 关键行为 |
|---|---|
| `read` | 1-based 行号、offset/limit、目录列举、超长行截断 |
| `write` | 自动建父目录 |
| `edit` | 精确模式要求唯一匹配（除非 `all=true`）；`mode=peg` 用 PEG 模式替换（未匹配报错） |
| `bash` | `/bin/sh -c`，合并 stderr，逐行流式读取，超时 kill，输出截断 |
| `grep` | 目录递归（跳过 .git/node_modules/target），literal 或 PEG，`path:line: text` |
| `eval` | 沙箱求值，返回 `输出 + => 值`；授予 read/write/edit/bash/grep 能力 |

## 7. 沙箱

```janet
(def env (make-env {:caps {...} :out buf}))
(compile (parse "(do ...)") env)
```

- 环境是普通表 + 原型链；`compile` 通过 `janet_resolve_ext` 沿原型查找**绑定表**
  （`@{:value fn}` / `@{:macro true}`），因此不在白名单里的符号是编译期错误。
- 白名单：算术、比较、数据结构、字符串、`peg/*`、`math/*`、`parse`、`json/*`、
  `print/printf`（写入缓冲区）以及会话授予的能力函数。
- 显式排除：`os/*` `file/*` `net/*` `ev/*` `ffi` `import` `require` `dofile`
  `compile` `eval-string` `marshal` `fiber/*` `dyn`.
- 结果表：`{:ok :value :output :error}`；`value` 用 `%j`（不可序列化则 `string`）。

## 8. 快照

写入文件的是：

```janet
{:version 1 :created <ts> :cwd "..." :ctx <harness>
 :fiber <suspended fiber> :pending [:tag payload] :session-id "..."}
```

- `:ui` 在 marshal 前临时移除（进程相关），恢复时由调用者装回。
- C 函数/abstract 通过 `(env-lookup (curenv))` 反转成 `value -> symbol` 注册表；
  `unmarshal` 用正向表解析。
- 恢复：`(run-fiber ctx fiber {:initial result})`，`result` 就是挂起 effect 的返回值。
  不传 `:value` 则重新 dispatch 同一个 pending effect（确定性重放）。
- 恢复会话落到新文件（`branch!`），原始日志不变。

## 9. 自进化

### 9.1 候选环境

`plugin-env` 只含扁平的 harness API（`add-tool` `handle` `intercept` `provide`
`tool` `loaded?` …）、纯函数与 `json/encode|decode`，没有 os/file。

### 9.2 场景

`evolve/scenario-scripts` 定义 7 个确定性场景，每个包含：临时工作区文件、
mock 脚本、期望的最终文本 / 工具序列 / 工具输出子串 / 是否允许工具报错 /
可选的 workspace 校验函数。运行器为每个场景新建 harness + session，
挂 core + 候选，驱动 `loop-fn`，收集指标（tokens、步骤、耗时）。

### 9.3 准入与谱系

```janet
{:plugin :wordcount :version 1 :hash "..." :parent "..."
 :verdict :admitted|:rejected :reasons @[...] 
 :eval @{:pass :passed :total :tokens :results @[...]} 
 :static @{:forbidden @[...]} :at <ts>}
```

通过后写入 `~/.ontrop/lineage/<hash>/plugin.janet`、`evidence.janet`、
`meta.janet`，并向 `index.janet` 追加 entry；随后 `harness/remount` 热切换。
回滚按 hash/名字查找 entry，重新编译源码并 `remount`。

候选不限于工具：它可以在 `setup` 里 `intercept` 任意 effect（如 `:llm/complete`
裁剪上下文、`:ctx/compact` 改写压缩策略、`:tool/exec` 加策略），因此"自进化"
覆盖的是 Harness 本身。`examples/candidates/context-trim.janet` 是这条路径的示例，
`tests/test-evolve.janet` 断言拦截器确实改变了模型收到的上下文。

## 10. 安全模型

| 边界 | 机制 | 已验证 |
|---|---|---|
| 沙箱代码 → OS | 编译期符号解析 + 无 import | `tests/test-sandbox.janet` |
| 候选插件 → OS | 受限 plugin-env + 禁止符号扫描 | `tests/test-evolve.janet` |
| 工具 → 宿主 | 无内置沙箱；`deny-tools` 策略 + 工具级截断/超时 | `tests/test-loop.janet` |
| 会话 → 磁盘 | UTF-8 S-表达式，`%j` 转义；损坏行跳过 | `tests/test-session.janet` |

威胁模型：ontrop 是开发工具，**bash 工具就是 shell**，默认不受限；
对不可信输入使用 `eval` 沙箱或把进程本身放进容器/虚拟机。

## 11. 扩展指南

### 新工具

```janet
(add-tool ctx {:name "http-get" :description "..."
               :parameters {:type "object" :properties @{:url {:type "string"}}
                            :required @["url"]}
               :fn (fn [args ctx] (do-something (args :url)))})
```

### 新 effect

```janet
# loop 侧
(effects/emit :trace/span {:name "tool"})
# 插件侧
(h/handle ctx :trace/span (fn [p next ctx] (record p) nil))
```

### 新候选插件 / 新场景

候选插件放在 `examples/candidates/*.janet`（见现有三个），场景在
`evolve/scenario-scripts` 里增加一项即可；`ontrop evolve <file>` 会跑全套。

### 新 provider

在 `llm.janet` 增加 `*-complete`，返回统一结构，在 `complete` 的 `case` 注册；
SSE 解析器 `sse-parser` 与传输 `http-stream` 可直接复用。

## 12. 流式 REPL

REPL 不是"读一行、跑一轮、打印"的循环，而是**边跑边编辑**：

- **输入**：`term/start-input` 让 `/bin/cat` 继承 stdin，stdout 接到 `ev/read`；
  `line.janet` 把字节流解码成按键。TTY 下先 `stty raw -echo opost onlcr`（保留输出
  后处理，否则 `\n` 只下移不归零列，会出现阶梯错位；退出时按 `stty -g` 保存的串恢复），
  非 TTY（管道/CI）自动关闭回显与提示符。所有输出行在 TTY 下写 `\r\n` 作为第二道保险。没有 C 扩展、readline
  或 ncurses。
- **渲染**：只有一行是瞬态的 —— 提示符行。输出前 `
\e[J` 擦掉这一行，写完
  再重绘提示符、当前输入、ghost 和补全菜单，因此 scrollback、选中复制、`tmux`
  搜索都保持原生行为。
- **流式 Markdown**：`theme/make-stream` 按行缓冲 token，识别标题、列表、引用、
  代码围栏、行内代码与粗体；代码行统一加 `│ ` 导轨。未完成的行留在 buffer，
  不会出现半句话闪烁。
- **工具行**：`:tool-start` 把 spinner 和目标写进提示符；`:tool-end` 先擦掉提示符，
  一次性批量写出 `✓ verb target  meta · Nms`（read 只报行数，bash 成功隐藏 exit 0、
  失败展开末尾 8 行，grep 报命中数，edit 给红绿 diff），再重绘提示符。长输出折叠为
  `… +N lines (/expand <id>)`，按 id 从 `:tool-outputs` 取回。
- **turn 生命周期**：`agent/run` 在独立 `ev` fiber 中执行；主 fiber 继续消费按键。
  busy 时 Enter 进入 `:state :steer`，在下一个 effect 边界注入；Ctrl-C 置 cancel。
- **快照**：`/snap` 置 `:snap-armed`，`on-effect` 钩子在下一个 `:tool/exec` /
  `:llm/complete` 处 `marshal` 挂起的 loop fiber。
- **前缀路由**：`/` 命令、`,` Live Listener、`!` shell、`@` 文件补全、其余交模型。
- **命令注册**：`h/register-command!` 与工具同构，随插件 LIFO 卸载；补全直接读
  注册表，所以自进化出的插件会自动获得补全与 `/help` 条目。

提示符形如 `ontrop [model · tokens/budget] ❯`，busy 时替换为
`ontrop [⠙ read src/x.janet · tokens/budget] ❯`；超过 75% 预算 token 变琥珀。

发布构建（`tools/build.sh`）用去掉 docstring/source-map 的静态 `libjanet`
重链 jpm 生成的 image，把二进制从 1.04 MB 压到约 860 KB。

## 13. Web 控制台

`ontrop --web` 启动 `net/listen 127.0.0.1:<port>`，accept 循环为每个连接开一个 ev fiber。

- **SSE**：`GET /events` 升级为 `text/event-stream`；服务器为每个客户端维护一个
  `ev/chan`，`ui` 的 `:emit` 回调把事件 `ev/give` 给所有客户端（写失败即摘除）。
- **命令**：`POST /api/*` 解析 JSON（`util/keywordize`）后调用
  `agent/run`、`agent/steer`、`agent/cancel`、`agent/fork`、`agent/restore!`、
  `evolve/*`。`prompt` 在独立 ev fiber 中执行，HTTP 立即返回 `{"ok":true}`。
- **快照武装**：`POST /api/snapshot` 置 `:arm-snapshot`；下一轮 `:tool/exec`
  的 effect 钩子里 `snapshot/take`，随后广播 `snapshot` 事件。
- **配置**：`GET/POST /api/config` 只读写 provider/model/base-url/key/budget；
  key 只回 `hasKey`，写入后 `chmod 600` 并同步 live ctx。
- **静态资源**：`tools/embed.janet` 把 `web/index.html` 转成
  `src/ontrop/web_assets.janet`（`%j` 字面量），`jpm build` 时一起进二进制。
- **安全**：仅 localhost、无鉴权；不要 `--host 0.0.0.0` 暴露。
- **视觉**：`web/index.html` 的色阶、圆角、边框与双栏框架对齐 DeepSeek Harness
  的 Web 客户端（见 NOTICE）；`?static=1` 关闭 SSE、`?tab=config|snapshots|lineage`
  深链侧栏，二者用于无头浏览器截图与文档。

一个易踩的坑：`agent/run` 里的 turn fiber 必须由**小作用域**的
`make-loop-fiber` 创建，否则闭包会捕获调用者的 `opts`（其中可能含 UI/HTTP 句柄），
`marshal` 快照时就会报 “can only marshal stream with unsafe flag”。

## 14. 测试策略

- 每个模块一个套件，独立进程运行（`tests/run.janet`），避免初始化顺序掩盖问题。
- 确定性：mock provider、临时工作区、固定场景；没有网络依赖。
- 覆盖：JSON 往返、fiber 效应顺序/预算、挂载回卷、会话分支与压缩、
  沙箱逃逸矩阵、工具边界、快照注入、准入拒绝、CLI 四种模式、Web HTTP/SSE
  （真实子进程 + 真 socket）、键解码/UTF-8 宽度、行编辑与历史、Markdown 渲染、
  Live Listener、命令注册的可逆性。
