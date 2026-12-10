![ontrop](images/ascii-art-text.png)

[English](README.md) | 简体中文

一个周末搓出来的小玩具：**ontrop**，大概是体积最小的自进化 coding agent harness——基于现代 Lisp（Janet），整个单文件不到 1 MiB（`0.95 MiB`），源码也打包在二进制里。

两年前我算是个 Emacs 粉丝，被 Org-mode 和它逆天的自由度彻底折服，但受制于 Elisp 反直觉的语法和伴生维护成本，始终处于“能量微小但维护成本过高”的阶段，最后还是转投了 Vim 的怀抱。后来的故事大家都熟悉了，coding agent 的到来让 VS Code 都变得不那么必要，更别提这相爱相杀的哥俩，编辑器圣战彻底结束了。

但在某一天，也许是受 `pi` 和 `dsh` 的启发，突然觉得如果用一门现代 Lisp 写一个 agent，会不会有神奇的效果？于是有了 `ontrop`。现在我已经把它设成了自己的默认 shell，替代了原来的 `zsh`。

<a href="https://cdn.jsdelivr.net/gh/QiuYi111/ontrop@main/demo.mp4"><img src="images/demo.gif" alt="ontrop 演示：对话中途热加 /side 命令，然后 /rewind 撤销一次误删" width="100%"></a>

<sub><b>0:11</b> 对话中途零重启热加 <code>/side</code> 命令（并自修它引入的工具泄漏） · <b>0:41</b> <code>rm -f legacy.py</code> 把测试搞挂，<code>/rewind</code> 一键还原 · <a href="https://cdn.jsdelivr.net/gh/QiuYi111/ontrop@main/demo.mp4">高清 MP4</a></sub>

## 安装

```bash
# macOS (Homebrew)
brew install QiuYi111/tap/ontrop

# 或者 npx
npx ontrop

# 或者一键安装脚本
curl -fsSL https://raw.githubusercontent.com/QiuYi111/ontrop/main/install.sh | sh
```

*(选一种安装方式即可，避免 `PATH` 里多个同名二进制互相遮挡。)*

## 它有什么特点

### 1. 源码自带，运行期完全白盒热改

整个 `src/` 目录用 DEFLATE 压缩后直接塞进了这一个 0.95 MiB 的二进制里，并挂进 Janet 的 `module/loaders`。不管把文件拷到哪台机器上，你自己（`, (source "mods/core/agent-loop.janet")`）和模型读到的都是此刻正在跑的真实代码。

模块级的 `defn` 会编译成 C 层可重绑定的 live cell（`OntropLiveFn`），插件甚至核心逻辑（包括上下文拼装、`AGENTS.md` 加载、`SKILL.md` 路由）都可以在对话中途热改，不用重启。比如在运行时拦一下过长的工具输出，只需要 6 行（`examples/candidates/context-trim.janet`）：

```janet
# 运行期拦截 :llm/complete，截断过长的工具返回
(intercept ctx :llm/complete
  (fn [payload next _ctx]
    (def msgs (map |(if (= :tool ($ :role))
                      (merge $ {:content (truncate (or ($ :content) "") 500)})
                      $)
                   (payload :messages)))
    (next (merge payload {:messages msgs}))))
```

所有改动都会落成可读的 `.janet` 文件存在 `~/.ontrop/mods/` 下。虽然内置了隔离试跑机制（`:trial/mod`），但难免有时候大肥鱼还是会把它改炸；出事时可以单步回滚（`/rollback <name>`）、直接禁用（`/disable <name>`），或者用 `ontrop --safe` 干净启动。

### 2. 冻结执行态的时间旅行（`/snap` 与 `/restore`）

Janet 的协程（Fiber）可以把当前执行态直接冻结成快照，而不只是做会话树分叉。

`/snap [tag]` 会在工具调用前同时冻住两样东西：挂起的 Fiber 执行栈（headless 约 126 KB，REPL 约 240 KB），以及通过临时索引 `git write-tree` 拍下来的当前工作区（不会碰你真实的 `.git/index` 或 `HEAD`）。这样能完整保留案发现场，本地 shell 指令造成的文件副作用也能一起救回来。

`/restore <name> [redirect...]` 会把工作区和执行态一起还原，不用从头重跑前面的步骤，也可以直接在 `/tree` 里分叉试另一条路。因为反序列化后的 Fiber 会重新连回当前进程的 live cell，你甚至可以先热修一个有 bug 的函数，再 `/restore` 让后续调用直接跑新代码。加上 `--auto-snap` 可以在失败回合自动留快照（`examples/world-time-travel.janet`）。

### 3. 有点 Emacs 那味儿的原生终端 REPL

用原生终端流替代全屏接管的 TUI，系统的滚屏、复制选字和 `tmux` 都照常工作：

- **直接输入文字**：和模型对话，或者在工具执行中途插话纠偏。
- **`!cmd`**：跑 shell 命令，并把输出留在当前上下文里。
- **`,expr`**：直接在活进程里执行 Janet 表达式（查内部状态、临时挂个 `advice!` 或测个 hook）。通过 `,expr` 注册的东西会进一个临时的 `:eval/rent` 作用域，`/eval-clear` 可以一键清掉而不影响会话和正式 mod。
- **`/command`**：斜杠命令（`/snap`、`/restore`、`/evolve`、`/rollback`、`/disable`、`/mods`、`/tree`）。
- **`ontrop --shell`**：shell 优先模式（`examples/shell-first.janet`），平时当普通 shell 用，偶尔顺手叫一下 agent。

## 实测数据（0.7.1，macOS arm64）

| 指标 | 实测值 |
| :--- | :--- |
| 单文件体积（内置压缩后的 `src/`） | **0.95 MiB** (`995,408 B`) |
| 冷启动（`ontrop --version`，30 次中位数） | **6.2 ms** |
| REPL 首次提示符（PTY，5 次中位数） | **31.5 ms** |
| 空闲 / 单轮峰值内存（RSS） | **6.8 MB** / **11.8 MB** |
| Live cell 调用 vs 普通 `defn` | **~21 ns** vs **~22 ns** *(误差范围内)* |

本地离线复现（无需 API key）：`python3 tools/bench.py`

## 底层实现（以及为什么改了一点 VM 而不是直接用 `:redef`）

内核（`src/kernel/core.janet`）只靠四个原语撑起来：`scope`/`dispose!` 做作用域卸载、`OntropLiveFn` 与 `advice!` 做热替换、`yield` 做结构化 effect 拦截、以及内嵌压缩源码。

```janet
(core/advice! 'config/resolve (fn [orig overrides] (merge (orig overrides) {:max-turns 40})))
(core/revert! 'config/resolve)
```

<details>
<summary><strong>为什么对 Janet VM 做了小补丁，而不是直接用原生 <code>:redef</code>？</strong></summary>

Janet 原生的 `:redef` 对顶层直接调用很好用，但 `ontrop` 在实现中遇到了三个具体需求，最后选择加一个很小的 C 抽象类型（`OntropLiveFn`）：

1. **函数作为值存进表和回调**：代码里大量把函数放进工具表（例如 `{:read read-fn}`）、hook 列表和回调里。用 `:redef` 时，求值 `read-fn` 会立刻解包出当时的旧函数对象，热更新后表里存的还是旧版本。
2. **跨动态 mod 的 Fiber 快照重连**：`/restore` 希望反序列化后的 Fiber 能直接连回当前最新的函数实现（包括启动后才加载的用户 mod），不想在每次快照之间手动维护一份动态变化的 `rreg`/`reg` 注册表。把 `OntropLiveFn` 做成按符号名 `marshal`/`unmarshal` 可以直接解决。
3. **保住 `yield` 和尾调用**：在 `JOP_CALL` 和 `JOP_TAILCALL` 里直接拆包 cell（而不是走 C 的 `call` 钩子或套一层闭包），能让 `&opt`、`&named`、`& rest`、`yield` 和尾调用保持原生行为，不跨 C 栈边界。

**补充细节：**
- **自递归**：模块级 `defn` 会先绑定一个空 cell，再把编译好的函数发布进去，所以递归调用也会经过 cell。
- **原生边界**：引导模块（`util`、`core`、`sources`）、私有 `defn-` 以及函数体内部的嵌套 `defn` 保持为普通原生函数。

</details>

## 离线试用与源码构建

```bash
# 不配 API key 跑一遍脚本或进离线 REPL
ontrop --provider mock --script examples/mock-hello.janet -p "hi"
ontrop --provider mock --no-setup --safe

# 只读模式（保留源码自省，禁止自我修改）
ontrop --no-evolve
```

```bash
# 从源码构建（需要 cc、python3、curl、tar，首次运行会自动拉取并 patch Janet 1.43.1）
sh tools/build.sh

# 运行端到端测试
.build/janet-1.43.1/build/janet tests/run.janet
```

更多离线示例（`effects-demo`、`world-time-travel`、`self-evolve`、`evolve-loop`）在 `examples/` 目录下。

## 提前说清的边界

- **HTTPS 委托给系统 `curl`。** 这个 0.95 MiB 的二进制里没有打包 TLS 库和 `libc`。
- **Mod 拥有你当前用户的全部权限。** 和 `~/.emacs` 或 shell 脚本一样，`~/.ontrop/mods/` 可以访问你的完整环境；想锁死可以用 `--no-evolve` 或 `--safe`。
- **快照只冻结 VM 和 git 工作树，管不到外部世界。** 已经发出去的外部 API 请求、数据库改动和后台进程无法回滚。
- **恢复后的 Fiber 在后续调用时切到新代码。** 如果 Fiber 当时正好 `yield` 在某个旧函数栈帧里，当前活跃栈帧会继续跑完旧字节码，之后的 live cell 派发才会走新实现。
- **Live cell 只覆盖模块级 `defn`，不覆盖 `,expr`。** 用 `, (defn ...)` 临时定义的函数是普通闭包，不能挂 `advice!` 或 `/rollback`。
- **macOS 发布版二进制未签名。** 安装脚本会自动清除 quarantine 属性；Linux 用户可以通过 `sh tools/build.sh` 直接从源码构建。