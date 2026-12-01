# 里程碑与验收

PDF 建议的 4 个里程碑已全部落地。每个里程碑都给出交付物与可复现的验收命令。

## M1 — Pi 最小可行内核（≈400 行 Janet）

**交付物**
- 流式 LLM 客户端：OpenAI 兼容（含 DeepSeek/Ollama/OpenRouter）与 Anthropic；
  curl + 异步 SSE 读取；mock / echo 离线 provider。（`llm.janet`）
- 4 个基础工具 + `grep` + `eval`：read（行号/offset/limit/目录）、write、
  edit（精确唯一匹配 + PEG 模式）、bash（超时/合并输出/截断）。（`tools.janet`）
- 单文件 S-表达式会话日志、`tree`、`fork`、`rewind`、压缩、持久化。（`session.janet`）
- Print / REPL / JSON-RPC / SDK 四种模式。（`main.janet`、`agent.janet`、`ui.janet`）

**验收**
```bash
janet src/main.janet --provider mock --script examples/mock-tools.janet \
  --cwd /tmp/ws -p "summarize sample.txt"
janet src/main.janet tree ~/.ontrop/sessions/<id>.janetl
janet tests/test-tools.janet && janet tests/test-session.janet && janet tests/test-llm.janet
```

## M2 — Micro-Cordis 效应内核（≈250 行 Janet）

**交付物**
- `harness.janet`：ctx 表、handler/interceptor 链、工具/服务注册、挂载依赖校验、
  LIFO 回卷、`clone-harness` 作用域、`describe` 自省。
- `effects.janet`：`emit` + `run-fiber` 调度器（含预算、`initial` 恢复、on-effect 钩子）。
- 所有能力拆成插件：`plugins/core.janet` 提供 6 个 effect + 6 个工具；
  `loop.janet` 只发 tag。
- Pi 式 Steer：`/steer`、运行中键入、JSON-RPC `steer` 都在 effect 边界注入。
- 取消、`max-steps`、`deny-tools`。

**验收**
```bash
janet examples/effects-demo.janet
janet tests/test-harness.janet && janet tests/test-effects.janet && janet tests/test-loop.janet
printf '{"jsonrpc":"2.0","id":1,"method":"prompt","params":{"prompt":"go"}}\n...' \
  | ontrop --json --provider mock --script s.janet   # steer 生效
```

## M3 — Janet 原生沙箱与活体时间旅行（≈250 行 Janet）

**交付物**
- `sandbox.janet`：`make-env` 能力域 + `compile`；白名单纯函数 + 会话能力；
  输出捕获、输出/代码长度上限、错误归一化。
- `tools.janet` 第 5 个原语 `eval`：把多轮工具调用压缩成一次求值。
- `snapshot.janet`：`marshal` 挂起 Fiber + harness + pending effect；
  `load`/`resume` 支持确定性重放与注入任意 effect 结果；`branch!` 隔离日志。
- REPL `/snapshot` `/restore` 与 JSON-RPC `snapshot`/`restore`。

**验收**
```bash
janet examples/time-travel.janet          # 129KB 快照，两条执行分支
janet tests/test-sandbox.janet            # 12 个隔离断言
janet tests/test-snapshot.janet           # 注入 / 双分支 / 独立恢复
```

期望输出片段：
```
snapshot size: 128.9K
suspended on: tool/exec
branch B tool said: deploy: RED (injected by time travel)
```

## M4 — DSH 式证据驱动自进化（≈300 行 Janet）

**交付物**
- `evolve.janet`：候选源码编译（受限 env）、7 个确定性场景回放、
  静态禁止符号检查、内核插件名保护、准入判定。
- 谱系：`~/.ontrop/lineage/<hash>/{plugin,evidence,meta}.janet` + `index.janet`，
  同 `:name` 自动记录 parent hash。
- 热切换：`remount`；回滚：按 hash/名字重新编译并切换。
- Agent 自带工具：`evolve` / `lineage` / `rollback`（Creator Mode）。
- CLI：`ontrop evolve <file>`、`ontrop lineage`、`ontrop rollback <hash>`。

**验收**
```bash
janet examples/self-evolve.janet
ontrop evolve examples/candidates/wordcount.janet
ontrop lineage
ontrop rollback <hash>
janet tests/test-evolve.janet
```

期望：v1 admitted → v2 admitted（parent=v1）→ 拒绝 read 的候选 rejected
（read-tool 失败）→ 越权候选 compile error → rollback 后 `shout` 消失。

## M5 — 内置 Web 控制台（附加）

**交付物**
- `src/ontrop/web.janet`：`net/ev` HTTP 服务、SSE 广播、REST 命令、
  配置热更新、快照武装/恢复、进化/回滚接口。
- `web/index.html`：零依赖单文件控制台（对话流、工具卡片、会话树、
  lineage、快照时间旅行、config 面板、Steer/Stop）。
- `tools/embed.janet`：构建期把 HTML 内嵌为 `web_assets.janet`。
- `--web` / `--port` / `--host` 与 `ontrop web` 子命令。
- 与 DSH 相同的 OpenCode 网关支持：`x-opencode-session` 自动头、
  `thinking_delta` 收集、非 SSE 错误体识别。

自举：`Cmd/Ctrl+K` 聚焦 / `Esc` 清空的片段由 ontrop 本身在 OpenCode 网关上生成后合入。

**验收**
```bash
make build
./build/ontrop --web --port 7788 &
curl -s localhost:7788/api/state | head -c 200
janet tests/test-web.janet        # 8 tests：HTML、state、SSE、prompt、fork、
                                  # snapshot+restore、config、evolve、shutdown
```

## M6 — ontrop 现代化 REPL（附加）

**交付物**
- `theme.janet`：4 级明度色板、TrueColor、NO_COLOR/TERM=dumb/管道降级、流式 Markdown、
  信息提示符与 spinner。
- `term.janet` + `line.janet`：`stty raw` + `cat` 字节泵、完整键解码、UTF-8 宽字符
  光标、历史、ghost 补全、输入行下方瞬态 slash 菜单（提交即擦除）。
- `repl.janet`：输出写在提示符上方、提示符重绘；工具单行折叠/耗时/`/expand`；
  运行中 Steer；`/snap` 武装快照。
- `commands.janet` + `plugins/commands.janet`：可逆命令注册表，4 组 23 条命令，
  与工具同一套 LIFO 卸载；补全从注册表派生。
- 前缀路由：`/` 命令、`,` Live Listener、`!` shell、`@` 文件补全。
- 发布构建：`tools/build.sh` 用无 docstring 的静态 Janet 重链，~860 KB。

**验收**
```bash
make test                     # 18 suites / 148 tests
make build && ./build/ontrop  # TTY：菜单/Tab/历史/Steer；管道：纯文本
printf ', (+ 1 2)\n/tree\n/quit\n' | ./build/ontrop --no-color --provider mock
```

## 总体验收

```bash
make test        # 18 suites / 148 tests，全绿
make build       # build/ontrop, ~860KB
./build/ontrop --version
```

## 未做 / 后续

- 全屏终端 TUI（当前为流式 REPL + 本地 Web 控制台）。
- 硬 CPU/内存配额（`eval` 只隔离能力；硬超时用 `bash` 或子进程）。
- 多 Agent 蜂群与 Unix Socket REPL（架构留了 `ev/spawn` + 独立 env 的口子）。
- 在线进化指标（当前准入用离线确定性场景；上线后可接真实轨迹回归）。
- 跨进程快照恢复的 CLI 入口（库层已可用：`snapshot/load` + `resume`）。
