# ontrop — 用 Janet 构建的极简自进化 Agent

> 一个 ~5600 行 Janet、单个 860KB 二进制的 coding agent。
> Pi 式的基础内核（工具 + 会话树 + 流式 REPL），加上 DSH 式的
> "没有特权内核" 插件架构与证据驱动自进化 —— 但全部用 Lisp 原语实现，
> 不引入 Cordis、不嵌入 QuickJS、不需要构建工具链。

```
$ ./build/ontrop --provider mock --script examples/mock-hello.janet -p "hi"
Hello! I am ontrop, running fully offline.

$ ./build/ontrop --web
ontrop web console  http://127.0.0.1:7788/
```

---

## 为什么是 Janet

PDF 里的核心论点：Node/TS 下需要 Cordis 来模拟的可逆副作用、需要 QuickJS 来跑
codemode、需要构建系统来热更新插件；在 Janet 里这些坍缩成语言原语：

| 目标能力 | Pi / DSH 的做法 | ontrop 的 Janet 映射 | 代码位置 |
|---|---|---|---|
| 极简工具 + codemode | 4 个工具；QuickJS 沙箱 | `eval` 工具 + `make-env` 能力域 | `sandbox.janet` |
| 零特权内核 | Cordis 插件容器 | 上下文就是一张表，插件只改表 | `harness.janet` |
| 时间可组合性 | `ctx.effect()` + Fiber 销毁 | 每个注册都记录 LIFO 撤销 thunk | `harness.janet` |
| 空间可组合性 | `ctx.inject` + 配置覆写 | 原型链 + `clone-harness` 作用域 | `harness.janet` |
| 执行控制（Steer/中断） | Step/Turn 状态机 | 可恢复 `yield` 代数效应 + 边界注入 | `effects.janet`, `loop.janet` |
| 会话树与持久化 | append-only JSONL / 分支 | S-表达式事件日志 + 分支标记 | `session.janet` |
| 运行模式 | TUI / Print / JSON-RPC / SDK | REPL / print / JSON-RPC / `agent.janet` SDK | `main.janet` |

两个只能靠 Janet 才自然的杀手级特性：

1. **活体执行态快照**：`marshal` 一个**挂在 yield 上的 Fiber**（连同闭包、
   环境表、Harness），`unmarshal` 后用不同的工具结果恢复 —— 分叉的是执行状态，
   不只是消息文本。见 `examples/time-travel.janet`。
2. **同像自进化**：插件就是 S-表达式，`compile` 在能力域里做语义检查，
   场景回放通过后原子写入 lineage 并热切换。见 `examples/self-evolve.janet`。

---

## 快速开始

### 离线（不需要任何 API Key）

```bash
janet examples/effects-demo.janet    # 微内核 + 可逆挂载
janet examples/time-travel.janet     # 执行态快照与分叉
janet examples/self-evolve.janet     # 提议 → 准入 → 提交 → 回滚

# 用脚本化的 mock 模型跑一轮
janet src/main.janet --provider mock --script examples/mock-hello.janet -p "hi"

# 工具调用流
janet src/main.janet --provider mock --script examples/mock-tools.janet \
  --cwd /tmp/ws -p "summarize sample.txt"
```

### Web 控制台（`--web`）

```bash
./build/ontrop --web                 # http://127.0.0.1:7788
./build/ontrop --web --port 0        # 随机端口
./build/ontrop web                   # 子命令形式
```

单文件、零依赖、编译进二进制的本地控制台（`web/index.html` + `src/ontrop/web.janet`）。
视觉与布局照着 **DeepSeek Harness** 的 Web 客户端重做：同一套深色 neutral-bluish
色阶、hairline 边框、8/12/16/28px 圆角、抬起的 composer 卡片和左右双栏框架；
实现是 ontrop 自己的，未复制 DSH 源码，归属声明见 [NOTICE](NOTICE)。

![ontrop web console](docs/web-console.png)

空状态：

![ontrop web console empty](docs/web-console-empty.png)


- **对话流**：SSE 增量文本、工具调用可折叠卡片（参数/输出/错误红标）、思考状态。
- **运行中 Steer / Stop**：输入框在 turn 运行时切到 steer，POST 到 `:state :steer`，
  在下一个 effect 边界注入；Stop 置 cancel。
- **会话树**：每条事件可点击 → fork；`rewind` 与 `/tree` 语义一致。
- **时间旅行**：`snapshot next tool call` 武装下一次工具调用，自动 marshal 挂起 Fiber；
  快照列表可 **restore** 并可选注入一个伪造的工具结果 → 同一瞬间的执行分叉。
- **自进化**：lineage 列表 + rollback；`/api/evolve` 可提交候选插件并展示证据。
- **配置**：看到 provider / model / base url / key 是否存在；保存会写
  `~/.ontrop/config.janet`（0600）并**热更新**运行中的 ctx，无需重启。

HTTP 接口（全部 localhost，无需鉴权，见下）：

| 方法 | 路径 | 作用 |
|---|---|---|
| GET | `/` | 内嵌单文件控制台 |
| GET | `/events` | SSE 事件流（`text-delta`/`tool-call`/`tool-result`/`turn-end`/`snapshot`…） |
| GET | `/api/state` | busy、config、session、messages、events |
| POST | `/api/prompt` | 开一轮（异步，事件走 SSE） |
| POST | `/api/steer` ・ `/api/cancel` | 中途引导 / 停止 |
| GET | `/api/session` `/api/lineage` `/api/snapshots` | 树、谱系、快照 |
| POST | `/api/fork` `/api/rewind` `/api/new` | 会话树操作 |
| POST | `/api/snapshot` `/api/restore` | 武装快照 / 恢复（可 `value` 注入） |
| POST | `/api/evolve` `/api/rollback` | 准入候选 / 热回滚 |
| GET/POST | `/api/config` | 读取 / 保存模型配置 |

> 自举证据：控制台的 Cmd/Ctrl+K / Esc 快捷键片段就是 ontrop 自己在 OpenCode 网关上
> 生成并合入的（`session s_1796047582`），验证了"模型 → 工具 → 自身源码"的闭环。

安全：只 bind `127.0.0.1`，无鉴权；任何本机进程都能调用，所以不要用 `--host 0.0.0.0`
把它暴露到网络。API key 只写不读（`/api/config` 只返回 `hasKey`）。

### 接真实模型

ontrop 与 DSH 使用同一套 OpenCode 网关（Anthropic 协议）：

```janet
@{:provider :anthropic
  :model "deepseek-v4.1-flash"
  :base-url "https://opencode.ai/inference/go/anthropic"
  :api-key "…"}                       # ~/.ontrop/config.janet, mode 600
```

网关要求 `x-opencode-session` 头；ontrop 在 base-url 含 `opencode` 时自动按会话 id
生成（`ontrop-<session>`），无需手写。也可以用任意 OpenAI 兼容端点：

```bash
export OPENAI_API_KEY=sk-...          # 或 ANTHROPIC_API_KEY / DEEPSEEK_API_KEY
janet src/main.janet -p "把 src/ontrop/loop.janet 里的注释翻译成英文"

# 任意 OpenAI 兼容端点（Ollama / vLLM / OpenRouter / DeepSeek）
janet src/main.janet --provider openai \
  --base-url http://127.0.0.1:11434/v1 --api-key ollama --model qwen2.5-coder -p "hi"

# Anthropic
janet src/main.janet --provider anthropic --model claude-sonnet-4-5 -p "hi"
```

配置文件 `~/.ontrop/config.janet`（S-表达式，不是 YAML/JSON）：

```janet
@{:provider :openai
  :model "gpt-4.1-mini"
  :base-url "https://api.openai.com/v1"
  :api-key "sk-..."
  :context-budget 48000
  :max-steps 64}
```

### 编译单二进制

```bash
make build
# 首次会下载 Janet 1.43.1 源码，编一个去掉 docstring/source-map 的静态 libjanet
# -> build/ontrop  (~860 KB, 无运行时依赖)
./build/ontrop --version
make test                # 18 个套件 / 147 个测试
```

`jpm build` 仍然可用（开发用，链接系统 Janet，约 1.04 MB）；`make build` 走
`tools/build.sh`，用 `-Os` + `JANET_NO_DOCSTRINGS` + `JANET_NO_SOURCEMAPS` 的
静态库重链同一个 image，这是单二进制稳定压在 1 MB 以内的关键。

---

## 五种运行模式

### 1. REPL：现代流式终端（不是全屏 TUI）

```text
ontrop [deepseek-v4.1-flash · 815/96k] ❯ 把 harness.janet 的 unmount 改成异常安全
  ✓ read src/ontrop/harness.janet (18ms)
    lines 40-95 of 233
  ✓ edit src/ontrop/harness.janet +4 -2 (9ms)
  · 4.2s · 2 steps
```

它保留终端原生滚屏、选中复制、`tmux` 搜索和管道，同时把**对话、slash 命令、
Lisp 实时求值**放在同一个输入面里：

- **信息提示符**：`ontrop [model · tokens/budget] ❯`；接近 75% 预算时 token 变琥珀色。
- **流式 Markdown**：标题、列表（`•`）、行内代码、代码块左侧统一灰轨 `│`；
  只渲染完整行，token 不会把屏幕刷成半句话。
- **工具单行折叠**：运行中用同一个提示符显示 Braille spinner；结束后定格为
  `✓ read path (12ms)`、`✓ edit path +4 -2`；长输出折叠成前两行 + `… +N lines (/expand)`。
- **瞬态补全菜单**：输入 `/` 或 `@` 时在输入行下方展开最多 5 条候选，
  方向键选择、Tab 补全、Enter 提交即擦除，scrollback 不留任何菜单残影；
  未补全部分以暗灰 ghost 显示。
- **完整行编辑**：UTF-8/中文宽字符光标、`⌘/Ctrl+K` 聚焦、`Esc` 清空、
  Ctrl-A/E/U/K/W、↑/↓ 历史（持久化到 `~/.ontrop/history`）。
- **运行中 Steer**：turn 跑着时照常打字回车，输入变成 steer 消息，在下一个
  effect 边界注入（`/tree` 里能看到它是第 6 条 user 事件，而不是被杀掉重开）。

#### 前缀路由

| 首字符 | 去向 | 例子 |
|---|---|---|
| 普通文本 | LLM；运行中则 steer | `把 loop.janet 的注释翻译成中文` |
| `/` | 插件注册的 slash 命令 | `/ctx` `/snap before-edit` `/lineage` |
| `,` | **不经过模型**，直接在活体 harness 求值 | `, (h/describe ctx)` `, (length (h/tool-names ctx))` |
| `!` | 本地 shell（输出留在终端） | `!git status --short` |
| `@` | 文件路径补全（可插入 prompt） | `重构 @src/ontrop/lin<Tab>` |

#### 命令矩阵（全部是可逆注册项，`/plugins` 卸载即消失）

| 组 | 命令 |
|---|---|
| 执行态时间旅行 | `/snap` `/rewind <id>` `/tree` `/fork [id]` |
| 自进化 / 零特权内核 | `/plugins` `/reload` `/evolve <file>` `/lineage` `/rollback <hash>` |
| 上下文 / 会话 | `/ctx` `/compact` `/model [name]` `/expand [n]` `/session` `/new` |
| 工作区 / agent | `/tools` `/steer <text>` `/cancel` `/diff` `/copy` `/undo` `/help` `/quit` |

实现上没有一个巨大的 `case`：`commands.janet` 定义命令表，`plugins/commands.janet`
在挂载时通过 `h/register-command!` 注册；卸载插件时 LIFO 清理会同时移除命令和补全。
自进化新增的插件因此可以"长"出自己的 slash 命令，回滚时自动消失。

颜色遵循 `NO_COLOR` / `TERM=dumb` / 非 TTY；如果宿主环境导出了 `NO_COLOR` 但你想强制
彩色，用 `ONTROP_COLOR=1 ./build/ontrop`（`ONTROP_COLOR=0` 反之）。工具行按类型渲染：
`read` 只报行数，`bash` 成功隐藏 `exit: 0`、失败展开末尾 8 行，`grep` 报命中数，
`edit` 给红绿 diff；预览一律按终端宽度硬截断并带 `│` 导轨，折叠提示带
`/expand <id>` 编号。

输入层不引入 readline/ncurses/C 扩展：`term.janet` 用 `stty raw -echo` 进原始模式，
让 `/bin/cat` 继承 stdin 把逐字节输入送进 `ev` 循环；`line.janet` 负责编辑、历史、
补全与重绘。非 TTY（管道/CI）自动退回纯文本，不打印提示符。

### 2. Print（脚本/CI）

```bash
ontrop --provider mock --script s.janet -p "do it"   # 文本流到 stdout，工具轨迹到 stderr
```

### 3. JSON-RPC（编辑器和 GUI 用）

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"ping"}' \
  '{"jsonrpc":"2.0","id":2,"method":"prompt","params":{"prompt":"hi"}}' \
  '{"jsonrpc":"2.0","id":3,"method":"shutdown"}' | ontrop --json
```

方法：`ping` `prompt` `steer` `cancel` `tree` `history` `fork` `rewind`
`session` `snapshot` `restore` `lineage` `evolve` `shutdown`。
流式事件以 `{"type":"text-delta"|"tool-call"|"tool-result"|"status"|"event"}` 行推送；
`steer`/`cancel` 在 `prompt` 执行期间仍然可用。

### 4. Web（`--web`）

见上文“Web 控制台”。

### 5. SDK

```janet
(import ./src/ontrop/agent :as agent)
(import ./src/ontrop/ui :as ui)

(def a (agent/make-agent {:overrides @{:provider :mock}
                          :ui (ui/make {:mode :print})
                          :mock-script @[{:content "hello"}]}))
(agent/run a "hi")          # -> {:content "hello" :steps 1 :stopped :end-turn}
(agent/steer a "also read the docs")
(agent/cancel a)
(agent/tree a)
```

---

## 架构

```
src/main.janet            CLI：参数、REPL/print/json、子命令、输入泵
src/ontrop/
  harness.janet           微 Cordis：ctx 表、mount/unmount、LIFO、拦截器、工具、服务
  effects.janet           emit/run-fiber：把挂起 Fiber 的 yield 变成 effect 调度
  loop.janet              48 行 agent loop —— 只认识 effect tag
  context.janet           系统提示分节、token 估算、压缩
  session.janet           S-表达式事件日志、树/fork/rewind、持久化
  llm.janet               OpenAI/Anthropic SSE 流、mock/echo、消息格式转换
  tools.janet             read/write/edit(PEG)/bash/grep/eval
  sandbox.janet           能力域 + compile，原生 codemode
  snapshot.janet          marshal/unmarshal 活体执行态，恢复/分叉
  evolve.janet            场景回放、准入、lineage、提交、回滚、进化工具
  agent.janet             SDK：组装 harness、run/steer/cancel/fork/snapshot
  ui.janet                print/JSON 前端（同一事件流）
  repl.janet              现代流式 REPL：提示符、流式 Markdown、工具折叠、前缀路由
  theme.janet             降噪色板 + 流式 Markdown 渲染器 + 信息提示符
  term.janet              原始模式、键解码、UTF-8 宽度与异步字节泵
  line.janet              行编辑、历史、ghost 补全、瞬态 slash 菜单
  live.janet              `,expr` 活体求值环境
  commands.janet          slash 命令表（可逆注册）
  web.janet               内嵌 HTTP + SSE 控制台（net/ev，无依赖）
  web_assets.janet        由 tools/embed.janet 生成的单文件 HTML
  config.janet            默认值 < 配置文件 < 环境变量 < CLI
  json.janet              零依赖 JSON 编解码（约 340 行）
web/index.html            控制台源码（对话、树、谱系、快照、配置）
src/plugins/
  core.janet              唯一接触外部世界的插件：六个 effect + 六个工具
  evolution.janet         挂载自进化工具
tests/                    18 个套件 / 147 个断言
examples/                 三个离线演示 + mock 脚本 + 候选插件
```

### 一次 turn 的真实数据流

```
agent/run
  └─ fiber = (fiber/new (fn [] (loop/loop-fn ctx input)))
      └─ effects/run-fiber  ← 调度器
           resume fiber
             loop 内: (yield [:effect :session/append ...])
           dispatch :session/append ──► plugins/core.janet ──► session.janet
           resume fiber 携带结果
             ...
             (yield [:effect :llm/complete ...])
           dispatch :llm/complete ──► llm.janet ──► curl ──► SSE ──► ui/delta
             ...
             (yield [:effect :tool/exec ...])
           dispatch :tool/exec ──► 政策检查 ──► tools.janet
             ...
           (yield [:effect :ctx/compact ...]) ──► 压缩（超预算时）
           (yield [:effect :steer/poll ...]) ──► 注入用户中途输入
```

`loop.janet` 全文没有任何 provider、工具名、文件路径或终端代码。

### Effect 目录

| tag | payload | 返回 |
|---|---|---|
| `:ctx/build` | `{}` | `{:messages [...] :tools [...] :system "..."}` |
| `:llm/complete` | `{:messages :tools :model ...}` | `{:content :tool-calls :usage :stop-reason}` |
| `:session/append` | `{:type :content ...}` | 落盘后的事件 |
| `:tool/exec` | `{:call {:id :name :arguments}}` | `{:content :is-error}` |
| `:ctx/compact` | `{}` | 压缩后的消息数组 |
| `:steer/poll` | `{}` | 待注入的 user 消息数组 |

### 插件协议

```janet
@{:name :my-plugin
  :version 1
  :deps @[:core]
  :description "what it does"
  :setup
  (fn [ctx]
    (add-tool ctx {:name "hello" :description "say hi"
                   :parameters {:type "object" :properties @{}}
                   :fn (fn [args ctx] "hi")})
    (intercept ctx :tool/exec
               (fn [payload next ctx]
                 (string "[audit] " (next payload))))
    nil)}
```

`mount` 时 `add-tool`/`handle`/`intercept`/`provide` 自动登记撤销 thunk；
`unmount` 按 LIFO 逆序回卷，失败被 `protect` 包裹，不会留下半挂载状态。
`/plugins`、`(h/describe ctx)` 可随时自省。

### 自进化（证据优先）

1. **Propose** — Agent 调 `evolve` 工具，传入一段 S-表达式源码。
2. **Admit** — 源码在只含 harness API + 纯函数的 env 里 `compile`；
   静态检查拒绝 `(os/` `(file/` `(import` 等；随后挂进 *候选* harness，
   用 mock 模型 + 7 个确定性场景（临时工作区）回放。
3. **Commit** — 全部场景通过才写 `<hash>/{plugin,evidence,meta}.janet`、
   追加 `index.janet`，然后 `unmount + mount` 热切换生产 harness。
4. **Rollback** — 任一历史 entry 可按 hash/名字回滚，实时生效。

```
$ janet examples/self-evolve.janet
baseline: 7/7 scenarios pass, 90 tokens
propose v1: wordcount tool            -> admitted, committed 2664087f...
propose v2: + shout, parent = v1      -> admitted, parent 2664087f...
propose bad candidate: denies read    -> rejected (read-tool failed)
propose host-escaping candidate       -> compile error: unknown symbol os/execute
```

### 沙箱（原生 codemode）

```janet
(eval "(map (fn [f] (read f)) (list-files))")
```

`eval` 工具在 `(make-env base)` 里 `compile` 用户代码：base 只有白名单纯函数 +
本会话授予的能力函数，原型链指向 nil，因此 `os/*`、`file/*`、`net/*`、`ffi`、
`import`、`compile`、`marshal` 全部是**编译期**未知符号。模型可以一次求值
批量读 20 个文件、用 PEG 抽签名、用 `json/encode` 汇总，而不是 20 次工具往返。
详见 `sandbox.janet` 与 `tests/test-sandbox.janet`（12 个隔离性断言）。

### 执行态时间旅行

```janet
(agent/run a "check deploy" {:on-effect (fn [ctx tag payload fiber]
                                         (when (= :tool/exec tag)
                                           (snapshot/take ctx fiber [tag payload]
                                                          {:tag "before-read"})))})

(def shot (snapshot/load "~/.ontrop/snapshots/before-read.jimage"))
(snapshot/resume shot {:value {:content "deploy: RED" :is-error false}
                       :branch true})
```

快照里是 `{ctx, suspended fiber, pending effect}`：闭包、词法环境、harness 注册表、
挂起中的 continuation 全部由 `marshal` 序列化（C 函数/abstract 通过 `env-lookup`
注册表按符号固定）。恢复时可以重放原副作用，也可以注入任意结果 —— 同一瞬间的
两条执行分支。见 `examples/time-travel.janet`（约 129KB 快照）。

---

## 命令速查

```
ontrop [options] [prompt]
  -p, --print <prompt>     一次性
  -r, --repl               REPL（默认）
      --json               stdio JSON-RPC
      --provider <name>    openai | anthropic | mock | echo
      --model / --base-url / --api-key / --script / --config
      --session <file>     恢复会话
      --cwd <dir> --max-steps <n> --no-color --verbose

ontrop sessions                 列出会话
ontrop tree <file>              打印会话树
ontrop snapshots                列出执行态快照
ontrop sandbox-exec <file>      在沙箱里求值
ontrop lineage                  列出进化谱系
ontrop evolve <plugin-file>     准入 + 提交候选插件
ontrop rollback <hash|name>     热切换回历史版本
```

---

## 设计取舍（诚实版）

- **用 `yield` 而不是 `(signal 0 ...)`**。Janet 的 user signal（0-7）不可恢复
  （恢复会报 `cannot resume fiber with status :user0`）；`yield` 是可恢复的一次性
  continuation，正是代数效应 handler 需要的原语。`signal` 仍用于取消/中断路径。
- **HTTPS 交给 curl**。Janet 核没有 TLS 模块；`curl` 在目标平台上无处不在，
  请求体走临时文件（避免大历史塞满管道），SSE 通过 `ev/read` 异步读，
  流式输出与中途 steer 都不阻塞。
- **Web 控制台视觉参照 DSH**。设计 token（色阶、圆角、边框、布局）对齐 DeepSeek
  Harness 的 Web 客户端，代码独立实现；不再是一眼"自制"的样式。
- **没有全屏 TUI，但有本地 Web 控制台**。终端保持原生滚屏/复制/管道组合；
  需要可视化（会话树、执行态分叉、进化谱系）时用 `--web`，仍是同一个无特权内核。
- **Web 无鉴权，只绑 localhost**。它是本机开发控制台，不是多租户服务；
  需要远程访问请自己套 SSH 隧道或反代。
- **沙箱隔离的是能力，不是 CPU**。`eval` 可以耗 CPU（恶意代码），但它无法
  访问 OS；硬超时请用 `bash` 工具或把 ontrop 当子进程跑。文档与测试都写清了这条边界。
- **进化评估用 mock 模型 + 固定场景**。离线、毫秒级、确定性；真实模型的
  非确定性留到"录用后"的在线指标，避免准入变成随机抽奖。
- **内容哈希是双 32-bit 多项式**（16 hex），用于谱系寻址，不声称抗碰撞。

## 与 Pi / DSH 的对齐

| 能力 | 状态 |
|---|---|
| 4 基础工具 + 编号读取 / 唯一匹配编辑 / 超时 bash | ✅ 另加 `grep`、`eval` |
| 会话树、fork、append-only 日志 | ✅ |
| TUI / Print / JSON-RPC / SDK | REPL / Print / JSON-RPC / SDK（无全屏 TUI） |
| 运行中 Steer、取消 | ✅（REPL 与 JSON-RPC 均可） |
| 插件热插拔 + LIFO 回卷 | ✅ |
| 上下文压缩 | ✅（模型摘要 + 确定性兜底） |
| 原生 codemode | ✅（能力域，无外部沙箱） |
| 执行态快照/恢复/分叉 | ✅（marshal 挂起 Fiber） |
| 证据驱动自进化 + 谱系 | ✅（场景回放 + 准入 + 回滚） |
| 单二进制 | ✅ ~860KB |
| 内置 Web 控制台（DSH 风格，SSE + 时间旅行可视化） | ✅ `--web` |

## 开发

```bash
make test                            # 12 个套件
janet tests/test-sandbox.janet       # 单跑一个套件
janet tools/check-parens.janet src/ontrop/*.janet   # 括号平衡检查
janet tools/embed.janet                              # 改完 web/index.html 后重新内嵌
jpm build                            # 单二进制
```

## 目录

- `docs/ARCHITECTURE.md` — 模块、协议、数据格式、安全模型
- `docs/MILESTONES.md` — M1–M4 交付物与验收命令
- `examples/` — 离线演示、mock 脚本、候选插件
- `tests/` — 12 个套件 / 110 个测试
