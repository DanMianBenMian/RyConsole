---
name: ryconsole-autorun
description: >-
  通过**局域网直连**或 **RyConsoleServer 远程连接（Cloudflare 隧道，跨网/外出用）**把 JS 代码送到 iPad 上的 RyConsole 执行，并取回结果（AI 在电脑端，iPad 只负责「执行 + 回传」）。
  当需要在真机 iPad 上跑 iOS 探针 / IOKit 调用 / 沙盒能力测试 / 执行任意 JS 并拿到输出与返回值时使用。
  ★ **两套拓扑别用错**：同一 Wi-Fi/热点 → 模式一（局域网直连，`ryc_autorun.py` 连 iPad `:8899`）；不在同一网（学校 4G / 外出）→ 模式二（远程连接，`ryc_remote.py` 连家里 PC 的 RyConsoleServer，经隧道）。旧版 Skill 只写了模式一，跨网照做必连不上。
  典型触发：「在 iPad 上跑这段 JS」「用 RyConsole 执行」「真机验证这个探针」「把结果传回来看」。
  内置轮询契约：提交后每 3 秒查一次结果、最多 12 次；并含全部实踩坑点（连不上的四要素、
  面板必须先启动、V2.2 起监听期自带后台保活（可切后台/锁屏）、print 捕获语义、轮询未完成的判定与处置）。
  ★ 关键坑（v1.0 实测）：提交必须用 JSON body（form 分支不做 percent-decode，会静默失败）、
  job 只活 ~36s（超时变 404 而非报错）、`lsAppList()` 一次调用即崩进程、服务单线程（并发必坏）。
  ★★ 2026-09-30 血泪：**扫 syscall 号段（如 363–372）会把设备打成内核 panic 重启**（`syscallN` 的号段校验
  只挡越界号、挡不住合法特权号）→ 探针一律分级投放，先跑「无 FFI / 无 syscall / 调用数<20 / 秒级」的最小安全级。
  ★ 若官方 exe 只报 `unknown job`，改用直连客户端 `ryc.py` 看服务端原始响应。
  ★ V2.4.14 起：移动数据 / 个人热点环境也能连（服务端本就绑 0.0.0.0，Wi-Fi 与热点/蜂窝**同时可达**）。
  用 envNet() 拿分类端点 {wifi?, hotspot?, cellular?, hasAny} —— 没有的那一类不出现；
  **主地址 Wi-Fi 优先**（已修"连着 Wi-Fi 却报热点 172.20.10.1"的 Bug）；网都没有时
  envServerStart() 直接报错、不启动监听。环境被探针搞脏用 envReset() 原地复位，不必重启 RyConsole
  —— ★ V2.4.15 起 envReset() **默认不停监听**（只清残留），半自动工作流不会被重置打断；要停传 envReset(true)。
  ★★ Agent 轮询纪律（钉死）：① 探针未出结果**不得结束对话/回合**，必须本回合等到底；
  ② **严禁**用 shell sleep 循环 / 反复单独命令去轮询——轮询只交给 `run` 的内置契约，
  长探针提交前用 `--interval/--max-polls` 调够（V2.4.20 起支持）。
  ★★ V2.6.8 起：资源页新增「App」段，内嵌 MetricMeasurement（非越狱全进程 CPU/内存监控）；
  CLI `mmProcesses({search,sort,limit})` 只回数据不开 GUI，`mmOpen()` 才开全屏窗口。
  ★ V2.6.4-2.6.7 桥修复链（callPtr 返回值保活 / PAC strip / void opts / 回调 trampoline + callbackPop）
  见文末「V2.6.x 桥修复史」——写 FFI/回调探针前先读，能省一轮崩溃。
agent_created: true
---

# RyConsole Autorun —— 用 iPad 当"执行手"

## 核心心智模型

```
AI（电脑端 / Ryan）  ── 写 JS ──▶  RyConsole（iPad，Autorun 服务）  ── 执行 ──▶  回传 JSON
        ▲                                                                          │
        └────────────────────────── 结果（output / result / error） ◀───────────────┘
```

**AI 不在设备上，也不需要在设备上**。iPad 只是一个「能碰底层接口的执行环境」，
所有判断、迭代、下一步决策都在电脑端（也就是你）这边做。
这绕开了端上算力的一切限制：不需要在 iPad 上跑模型。

## 两种连接模式（先选对！另一个 Agent 用不来多半是选错模式）

RyConsole 有**两套完全不同的连接拓扑**，Skill 旧版只写了模式一，所以跨网/外出时另一个 Agent 照做会连不上。先对表选：

| | 模式一 · 局域网直连（Autorun） | 模式二 · 远程连接（RyConsoleServer） |
|---|---|---|
| 适用 | 电脑与 iPad **同一 Wi-Fi / 热点** | 不在同一网（学校 4G、外出、跨城）——iPad 无固定可达 IP |
| 拓扑 | 电脑 `ryc_autorun.py` → iPad `:8899` HTTP | 电脑 → **家里 PC 的 RyConsoleServer**（经 Cloudflared 隧道）→ iPad WS |
| 要什么 | iPad 起 Autorun 监听（8899） | 家里 PC 常开 RyConsoleServer + 隧道；iPad 点「远程连接」 |
| 客户端 | `tools/ryc_autorun.py`（本 Skill 自带） | `tools/ryc_remote.py`（本 Skill 自带，零依赖） |
| 鉴权 | 无（同网信任） | **必须带 token**（config.json / GUI 显示） |
| 协议 | HTTP `/submit` `/result` `/ping` | WebSocket `/ws/console`（auth→run→收 result） |
| 断网降级 | — | WS 被掐时 iPad 端自动降级 HTTP 长轮询（无需 Agent 处理） |

**决策一句话**：电脑能 `ping` 通 iPad 的 `:8899` → 用模式一；连不上（尤其学校/蜂窝）→ 用模式二。你（AI）在电脑端，RyConsoleServer 也跑在电脑端（或家里另一台常开机），所以**模式二里你和 Server 通常是同一台机器**，直接 `ws://127.0.0.1:8765/ws/console` 即可，不用走公网隧道。

## 模式二：远程连接（RyConsoleServer，跨网/外出用）

### 拓扑
```
AI（电脑端 / Ryan）──WS──▶ RyConsoleServer（家里 PC，:8765，常开）
                                │（经 Cloudflared 隧道 https://*.trycloudflare.com）
                                ▼
                          iPad RyConsole「远程连接」（WS / 长轮询降级）
                                │ 执行 JS
                                ▼ 回传 result/log
                       RyConsoleServer 转发回 AI 的 console WS
```
AI 不在设备上，也不需要在设备上。Server 是**中转**，只负责把你的 `run{code}` 推给 iPad、把 iPad 的 `result` 转发给你。

### 1) 家里 PC 启动 Server（一次性，常开）
```bash
# 隧道模式（推荐：iPad 在任何有网处都能连回）
python server.py serve --tunnel --headless
#   启动后日志会打印 ★ 公网地址: https://xxxx.trycloudflare.com  ← 给 iPad 用
# 同局域网/直连模式（电脑和 iPad 同网时，可省隧道）
python server.py serve --headless
#   （默认端口 8765；不加 --headless 会弹 tkinter GUI，人也能用网页推 JS）
```
- token：**首次启动自动生成**到 `RyConsoleServer/config.json`（不入库）。查看：`python server.py token`（这条只重生成，别乱跑）；GUI 里也显示。
- 依赖：Server 需要 `aiohttp`（运行它本就必备）。`ryc_remote.py` 客户端**零第三方依赖**（自带最小 WebSocket 实现），任意 Python 3.8+ 可跑。
- 公网地址每次重启隧道会变；iPad 上「远程连接」填**当前**地址 + token。

### 2) AI 用客户端推 JS（★ 给另一个 Agent 的直跑命令）
```bash
# 经隧道（iPad 在外网时，AI 在能访问公网的机器上）
python tools/ryc_remote.py --url https://<tunnel>.trycloudflare.com --token <TOKEN> --code-file probe.js

# AI 与 Server 同机（最常见：你俩都在家里 PC）→ 直连本地，不走公网
python tools/ryc_remote.py --url ws://127.0.0.1:8765/ws/console --token <TOKEN> --code "print(1+1)" --json

# 指定某台设备（多设备时）；不写默认 all
python tools/ryc_remote.py --url ... --token ... --code-file probe.js --target <devid> --timeout 120
```
- `--url` 自动归一化：`https://x.trycloudflare.com` → `wss://x.trycloudflare.com/ws/console`；`http://host:8765` → `ws://host:8765/ws/console`；也可直接给 `ws(s)://host/ws/console`。
- token 也可用环境变量 `RYC_REMOTE_TOKEN`。
- 输出：默认打印 `output` 与 `result`；`--json` 输出结构化 `{ok,output,error,logs}`。
- **默认就用这个客户端**，它内部 WS 阻塞等结果（不是 shell sleep 轮询），符合 Agent 轮询纪律。长探针加 `--timeout 120`（秒）。

### 3) 协议细节（手写客户端/排错时参考）
- 连 `ws(s)://<server>/ws/console`。
- **第一条消息必须是 `{"type":"auth","token":"<TOKEN>"}`**（否则服务端 15s 内关连接）。注意：服务端先收 auth 再发 `welcome`，与某些 WebSocket 客户端"先等 welcome 再 auth"的写法相反——直连客户端务必第一条就发 auth。
- 认证通过后服务端发 `{"type":"welcome","you":...,"list":[...],"tunnel":...}`。
- 发 `{"type":"run","code":"<js>","target":"all"|"<devid>"}` 推 JS。
- 收 `{"type":"result","from":"<devid>","ok":bool,"output":"...","error?":"..."}` 与 `{"type":"log","from":...,"text":"..."}`（流式打印）。
- 设备端 WS 被网络掐断时，iPad 自动降级 HTTP 长轮询（`/lp/device/register` + `poll` + `send`）——**这是设备端行为，AI 走 console WS 即可，无需关心**。

### 4) ★ 诊断铁律（连不上先看这里，别瞎改代码）
- **先查家里 PC 的 `server.log` / 控制台有没有 `device connected` 记录**：
  - **零 device 记录 = 数据帧根本没出网 / 被网络拦**（不是 App bug，也不是你的客户端 bug）。iPad 端「远程连接」没真正连上 Server（地址错 / token 错 / 隧道过期 / 学校网络掐 WS）。
  - 有 `device connected` 但没 `result` = JS 在 iPad 上没跑完或崩了，看 iPad 屏幕。
- iPadOS 27 beta 的 `didOpenWithProtocol` 会**提前误触**"已连接"——以**收到服务端 welcome** 为准，别信 App 本地显示。
- 隧道地址重启会变；token 在 `config.json`，改了要重填 iPad。

### 5) 与模式一（局域网直连）的差异注意
- 模式二**没有** `/ping`、`/submit`、`/result` 这类 HTTP 端点给 AI 用——AI 只走 `/ws/console`。模式一的 `ryc_autorun.py` 命令（`ping`/`run`/`eval`）在模式二**不适用**。
- 模式二的"设备在线"由 Server 的 `devices` 列表决定（iPad 连上 Server 才在线），不是 iPad 的 IP。
- 保活/灵动岛：模式二下 iPad 点「连接」即开远程保活 + 远程实时活动（☁️ 云图标），可切后台/锁屏；与模式一监听保活是两套独立机制。

## 模式一 · 局域网直连细节（前置条件，缺一不可）

| 条件 | 怎么确认 |
|---|---|
| iPad 上 Autorun 已启动 | 应用内打开面板点「启动」，或在控制台执行 `autorunStart(8899)`；**V2.4.16 起面板会按类列出全部可连地址**（`Wi-Fi http://…`、`个人热点 http://…`、`蜂窝 http://…`），不再只给一个 |
| iPad 与电脑同一网络（Wi-Fi / 个人热点 / 移动数据都行） | 电脑 `ping <iPadIP>` 能通。**拿不准连哪个地址就先 `envNet()`**：按类给出 `wifi` / `hotspot` / `cellular`，**没有的那一类不出现**；电脑在哪个网就挑哪一类的 `ip`（服务端绑 `0.0.0.0`，几个网同时可达） |
| RyConsole 处于**保活态** | V2.2 起点「启动监听」后自动保活（静音音频 + 后台任务续期）→ **可切后台 / 锁屏**；面板提示应为「● 正在监听 · 后台保活已开」，灵动岛/锁屏显示「监听中」。若面板显示未启动就是没开 |
| 端口一致 | 默认 `8899`（面板里可改） |

**先跑 `ping` 确认，再谈执行。** ping 不通时不要盲目重试，按下面报错表处理。

## 工具位置（路径不写死 —— 见下方「调用第一步」）

```
tools\ryc_autorun.py        # ★ 模式一（局域网直连）用这个（CLI，无第三方依赖；已可打包为单 exe ryc_autorun.exe）
tools\ryc_remote.py         # ★ 模式二（远程连接）用这个（零依赖 WebSocket 客户端，连 RyConsoleServer /ws/console）
tools\ryc_gui.py            # 电脑端图形界面（人看结果用；也可给 Agent 当控制接口）
tools\RunAutorunPanel.bat   # 双击启动 GUI（纯 ASCII，内含 %USERPROFILE% 运行时解析）
tools\logs\autorun_gui.jsonl# GUI 每轮交互追加落盘（Agent 直接读文件也能取结果）
```

> ⚠️ **软件位置不写死**：本 skill 不假设 `ryc_autorun.exe/.py` 的绝对路径（项目随工作区目录如带时间戳的 `2026-07-22-11-14-51` 移动 / 被清理后写死会断）。

**调用第一步（必做）**：AI 加载本 skill 后，按所选模式询问：
- **模式一（局域网直连）**：询问 `ryc_autorun` 可执行文件位置（`ryc_autorun.exe` 或 `ryc_autorun.py` 的绝对路径 / 所在目录）。拿到后记作 `<RYC_EXE>`；建议先跑 `<RYC_EXE> --help` 验证。解释器：纯标准库，任意 Python 3.8+ 均可；若用 `.exe` 则无需 Python 环境。
- **模式二（远程连接）**：询问 **RyConsoleServer 的 url + token**（家里 PC 起的 Server；`https://<tunnel>.trycloudflare.com` 或 `ws://127.0.0.1:8765/ws/console`，token 在 `config.json` / GUI）。记作 `<RYS_URL>` `<RYS_TOKEN>`；建议先跑 `python tools/ryc_remote.py --url <RYS_URL> --token <RYS_TOKEN> --code "print(1)" --json` 验证连通（能拿到 `ok:true` 即通）。
- 若本对话中用户已给过路径 / IP / url / token，直接采用，不必重复问。

## 命令速查（`<RYC_EXE>` = 上方询问用户得到的可执行文件位置）

```bash
# 0) 连通性（永远先做这一步）
<RYC_EXE> ping --host <iPadIP> --port 8899

# 1) ★ 标准动作：提交 + 自动轮询（默认每 3s × 12 次）
<RYC_EXE> run --host <iPadIP> --code-file <探针.js 绝对路径> --json --quiet

# 1b) ★ 长探针：自定义轮询间隔与次数（V2.4.20 起支持；不给则取服务端建议值，再退 3s × 12）
<RYC_EXE> run --host <iPadIP> --code-file <探针.js 绝对路径> --json --quiet --interval 3 --max-polls 100

# 2) 同步执行（代码很快时用；会占住连接）
<RYC_EXE> eval --host <iPadIP> --code 'return 1+1'

# 3) 手动两步（需要自己控制轮询节奏时）
<RYC_EXE> submit --host <iPadIP> --code-file <探针.js 绝对路径> --json
<RYC_EXE> result --host <iPadIP> --id j1 --json
```

> 探针 `.js` 文件用绝对路径（或相对 `<RYC_EXE>` 所在目录）；不要依赖当前工作目录。

**默认就用 `run`**：它已经内置了「提交 → 每 3 秒查一次 → 最多 12 次」的契约（≈36 秒上限，足够跑完并回传）。
不要自己写 sleep 循环去轮询 —— 用脚本里的 `run`，避免节奏不一致。
★ **自定义轮询（V2.4.20 起 `ryc_autorun.py` 支持）**：长探针（扫大量 selector、长时竞态等）用
`--interval <秒> --max-polls <次数>` 调大，例如 `--interval 3 --max-polls 100`（≈5 分钟上限）；
不给参数则取服务端建议值（`pollIntervalMs`/`maxPolls`），再退 3s × 12。别被默认 36s 上限误判为卡死。

### ★★ Agent 轮询纪律（用户钉死的两条硬规则，2026-09-25）

1. **提交探针后不许结束对话/回合**：只要探针还在跑（status=running 或还没拿到 done），AI 必须**在同一回合内等到底**——
   要么用足够大的 `--max-polls` 让 `run` 一次等完，要么手动 `submit` 后**本回合内**持续 `result` 到出结果。
   **严禁**「提交完就说『结果出来我再告诉你』然后结束回合」——job 有 TTL（300s），回合结束就等于丢结果。
2. **严禁用 Agent 自带的命令工具去轮询**：不要写 `for … do sleep … curl /result …` 这类 shell 循环，
   也不要反复单独发 Bash `sleep` / `curl` 命令凑结果——那会占满工具调用且看起来像卡死。
   轮询**只交给 `run` 的内置契约**（间隔/次数用 `--interval`/`--max-polls` 自定义）；预判探针会超过 36s，
   提交前就把 `--max-polls` 调够，而不是提交后再补轮询。
   例外：`run` 整体超时被打断时，改用**一次性** `result --id <jid> --json` 查一次（不算循环）。

## 电脑端图形界面（给人看；也给 Agent 当第二入口）

```bash
# 双击启动
tools\RunAutorunPanel.bat
# 或命令行（可预填目标；路径同 <RYC_EXE> 所在目录，记作 <RYC_EXE_DIR>）
<RYC_EXE_DIR>\ryc_gui.py --host 192.168.0.110 --port 8899
python ryc_gui.py --no-control          # 不启动 AI 控制接口
python ryc_gui.py --selftest --port 18899   # 无界面自测（需 mock 服务）
```

界面（深色科技风，与 iPad 端同一套配色）：顶栏 `iPad IP / 端口 / 连接`＋状态灯；
中部「发送到 iPad 的代码」编辑区（载入 .js / 另存 .js / 清空 / 执行，`Ctrl+Enter` 也可执行）；
下部「执行结果 / 回传内容」（状态 pill：待命→执行中→已回传/未回传，含往返毫秒、print 段、返回值段、错误段）；
底部「事件日志」逐次打印轮询进度。

### 内置 AI 控制接口（默认开，仅绑 127.0.0.1:8877）

GUI 在跑时，Agent 可以**不经过 CLI**直接驱动它 —— 好处是用户能实时看到"AI 正在发什么代码、回传了什么"：

```bash
GET  http://127.0.0.1:8877/status          # 目标/连接/忙闲/最近结果摘要
GET  http://127.0.0.1:8877/ping
POST http://127.0.0.1:8877/exec  {"code":"...", "host":"...", "port":8899}
GET  http://127.0.0.1:8877/result?id=j7
GET  http://127.0.0.1:8877/last            # 最近一次完整结果
GET  http://127.0.0.1:8877/log?n=80        # 事件日志文本
GET  http://127.0.0.1:8877/history?n=20    # 历史（不含代码，防爆量）
POST http://127.0.0.1:8877/stop
```

`/exec` 是**阻塞式**的：内部走完「submit → 3s 轮询 ×12」才返回最终 JSON（结构与 CLI 的 `run --json` 一致）。
Agent 发来的代码会自动回显到 GUI 编辑区，用户看得见。

**两条路怎么选**：GUI 没开 → 用 CLI；GUI 开着且希望用户旁观 → 走控制接口。
无论哪条，结果都会追加进 `logs\autorun_gui.jsonl`（GUI 路径）。

## 输出怎么读

```json
{
  "id": "j7",
  "status": "done",        // running / done
  "ok": true,               // 代码是否无异常
  "output": "print 的全部输出（多行）",
  "result": "代码 return 的值（已转成字符串；远程 ≤ build 64 不支持 return，改用 print 回传，此时 result 为 undefined）",
  "error": null,            // 有异常时是异常文本（含堆栈）
  "ms": 1234                // 执行耗时
}
```

- `ok:false` 且 `error` 有内容 → **代码本身报错了**（不是通信问题），读 `error` 改代码。
- `error` 里出现 `[JS Error]` 前缀 → 该行是 JS 异常，可能与 `output` 交错，注意区分。
- `status:"running"` 跑满 12 次 → 说明代码还没跑完（或卡住）。**不要无脑重试**：先让用户看 iPad 屏幕，
  确认 App 是否被系统回收（保活态的灵动岛/锁屏应仍显示「监听中」）、是否弹了系统弹窗（如局域网权限），
  必要时把代码拆小分步跑，或让用户重新点「启动监听」。

## ★ 提交与轮询的硬约束（v1.0 实测，2026-09-18）

服务端真实 API：

```
POST /submit   Content-Type: application/json   body: {"code":"<js>"}     (form/裸 JS 也支持)
               -> {"ok":true,"id":"j<session>-N","status":"accepted",
                   "pollIntervalMs":3000,"maxPolls":12,"jobTtlSec":300,"srcKind":"json"}
GET  /result?id=jN   -> {status, result, output, id, ms, ok, error, codeLen, srcKind, ts}
                        （过期 -> {"error":"job_expired","hint":...}；无此 id -> "unknown_job"）
GET  /ping           -> {ok, port, lanIP, jobs, busy, version, running,
                         hits, pid, session, lastCodeLen, lastCodeHead, lastSrcKind, lastPrim, jobTtlSec}
```

| # | 约束 | 症状 | 处置 |
|---|---|---|---|
| 1 | JSON body（**V2.2.2 起 form 也支持**） | 老版 form 分支不做 percent-decode：`%22`/`%28` 被当字面量送进 `new Function()` → SyntaxError 且 `ok:true`（完全静默）。**V2.2.2 已修**（完整 percent-decode + `srcKind` 标记；body 不像 form 就当裸 JS） | 仍推荐 `json.dumps({"code": code})` + `Content-Type: application/json` |
| 2 | job 保留 **300s**（V2.2.2 起） | 老版只活 ~36s，过期返裸 404。现在过期返 `{"error":"job_expired","hint":...}`（HTTP 200），`unknown_job` 才是真没这个 id | 长任务仍建议拆多轮；查 `/ping` 的 `jobTtlSec` |
| 3 | 服务单线程（V2.2.2 起 busy 返 **429**） | 并发 `POST /eval` → 后到的原本会被断连（`RemoteDisconnected`）。现在返回 `429 + retryAfterMs` | **仍要串行**：一次一个探针；长活走 `/submit` |
| 4 | 异常带 name+message+stack（V2.2.2 起） | 老版只留一行被截断的 stack，`error` 还是 null | 现在 `error` 字段有完整异常；自己包 try/catch 依然更稳 |
| 5 | `jobs` 计数会跳变、重启后 id 带会话前缀（`j<session>-<n>`） | 旧 id 查不到 | 别缓存 id 跨请求复用；`/ping` 的 `session`/`pid` 变化即"服务重启过" |

### 直连客户端（官方 exe 掩盖错误时用）

官方 `ryc_autorun.exe` 在 job 过期时统一报 `unknown job`，看不到服务端原始响应。备一个直连客户端：

```bash
python ryc.py <iPadIP> 8899 <probe.js>     # stderr 打印 /ping /submit 原始响应，stdout 打印完整 job 结果
```

关键实现（10 行）：
```python
body = json.dumps({"code": code}).encode("utf-8")
req = urllib.request.Request(f"http://{h}:{p}/submit", data=body, method="POST")
req.add_header("Content-Type", "application/json")
jid = json.loads(urllib.request.urlopen(req, timeout=25).read())["id"]   # 然后轮询 /result?id=
```

### 崩溃桥黑名单（v1.0 实测 → **V2.2.3 已修**）

| 桥 | v1.0 | V2.2.3 起 | 说明 |
|---|---|---|---|
| **`lsAppList()` / `lsAppCount()` / `lsAppListInfo()` / `lsAppInfo(bid)`** | ❌ 必崩 | ⚠️ **桥已修，但 iOS 27 的 LS API 本身是僵尸** | ARC 修复后桥层已安全（p33 对照实验：NSArray/NSMutableString 全通过）。但 2026-09-18 真机终诊（p33–p38）：`allInstalledApplications` / `allApplications` 是**僵尸方法**——`respondsToSelector:` = YES，但返回值对象头是**超出 48 位 VA 的哈希 `0x0a815da1cd...`**（疑 struct 返回 / ABI 变化，即 PRIMITIVES 红线"struct 返回方法不适用"的活案例），对它发任何消息必崩；`applicationForBundleIdentifier:` 已被**移除**（标准 unrecognized selector，可被捕获）；文件系统通道 `/private/var/containers/Bundle/Application` 沙盒拒。**iOS 27 沙盒内枚举 App 暂无通道，别再打 LS**。另注意：`listDir` 失败返回错误**字符串**，`.length` 会被误当条目数 |
| **`objc_msgSend` / `objc_msgSendSafe` 调标量-返回 selector** | ❌ 必崩 | ✅ 可用 | `count`/`length`/`intValue`/`isEqual:` 这类现在能直接调，返回值就是整数的十六进制串 |
| `objc_getClass` / `sel_registerName` / `objcDesc` | ✅ | ✅ | `objcDesc` 新增指针体检：把标量当对象传进来会返回提示串而不是崩 |
| `iokitOpen` / `iosurfaceProbe` / `lsWorkspace` / `memRead` / `objPtr` | ✅ | ✅ | 可放心用（`memRead` 只读本进程映射） |
| `openAutorunPanel()` | ❌ 必崩 | ✅ 可用 | 它从 **Autorun 连接线程（后台）** 读 keyWindow + present 视图 = 后台碰 UI → 段错误。已改为切主线程（返回 `OK:queued-on-main`） |
| `iokitMap` | ❓ | ✅ 用法明确 | **签名早已确定**：`iokitMap(conn, memType)`（就是 `IOConnectMapMemory64(conn, memType, mach_task_self(), …, kIOMapAnywhere)`）。一直回 `kIOReturnBadArgument` **不是签名问题**，而是多数 UserClient 没实现 `clientMemoryForType`。V2.2.4 起失败会给 `{ok:false, error, hint}`，并可用 **`iokitMapTry(conn)`** 扫 0..15 一次定论 |

> **崩溃根因（2026-09-18，安全研究 AI 源码级定位，已在 V2.2.3 修复）**：
> `main.m` 的 `objcMsgSendNative` / `objcMsgSendSafeNative` 用 `id ret = nil;` 接 `objc_msgSend` 返回值。
> ARC 下 `id` 是 `__strong`，**赋值即插入 `objc_retain()`**；当 selector 返回**标量**（如 `count` 返回 `0x1f`）时，
> `objc_retain(0x1f)` 去解引用非法地址 → **SIGSEGV**（信号级，`@try/@catch` 抓不到，所以表现为"一次调用即重启"）。
> 修法：**`__unsafe_unretained id ret`**（两处，各一行）。
>
> 定位手段（可复用）：① `readFile("ryconsole_crash.log")` 取栈（V2.2.1 起自动记录）；
> ② **pid 差分**：ping 拿 `pid` → 发探针 → 再 ping；pid 变了就是这条探针把进程打崩了（`/ping` 现带 `pid`/`session`）；
> ③ V2.2.2 起崩溃日志与 `/ping` 还带 **`lastPrim`**（崩溃时正在执行哪个原语），可直接点名。
>
> **★ V2.2.6 崩溃兜底改变了 ②**：探针触发的**用户态信号崩溃**（SIGSEGV/SIGBUS/…）不再重启进程 ——
> 本次执行以「触发崩溃，已兜底」返回，App 存活。所以：
> - **兜底开着时 pid 差分失效**（pid 不再变）→ 改看 `/eval` 返回的 **`guarded:true`** + `guardSignal/guardAddr/guardPrim`，
>   或 `/ping` 的 `guardHits / guardLastPrim / guardDegraded`；
> - **`guarded:true` = 这条代码确实会崩**（有价值的结论：找到了真实崩溃面），只是被拦了 —— **别当普通失败重试**；
> - 被拦下的那次执行状态可能不干净（`guardDegraded:true`），后续行为诡异就**重启 App 复位**；
> - 想真崩（验证崩溃本身 / 用 pid 差分）：探针里 `crashGuardSet(0)`，跑完 `crashGuardSet(1)`；
> - 边界：❌ 内核 panic（IOKit 内核侧 → 设备重启，用户态无解，且崩溃日志通常来不及写）❌ 看门狗卡死 ❌ 非布点线程。

## 报错处置表

### 错误自解释约定（V2.2.4 起，Bug6 修复）

**判据一句话：字符串里出现 `] error]` 就是错误**，不用猜。

| 形态 | 例子 | 怎么读 |
|---|---|---|
| 自解释串 | `memRead(h,0)` → `[memRead error] len must be 1..65536`<br>`sysctlGet("")` → `[sysctlGet error] name must be a non-empty string…` | 照它改参数 |
| 结构化 | `iokitMap(0,0)` → `{ok:false, error:"[iokitMap error] conn must be a handle…", hint:"…"}` | `error`=是什么，`hint`=下一步 |
| 裸码 | `iokitOpen("Foo")` → `-2`；`iokitCall(...).ret` → `0xe00002c2` | **先 `krWhy(kr)` / `machKrWhy(kr)`** 再判断 |
| **类型错** | `iosurfaceCreate("x")` → `[iosurfaceCreate error] props must be an object/dictionary (可省略), got string("x")  \|  签名: … \|  查参数: primHelp("iosurfaceCreate")` | 由 **`bridge_guard.js`** 在进入原生前拦住 |

**★ 为什么会有"类型错"这一档（V2.2.5 新增）**：原生桥的 block 参数是强类型的（`NSDictionary*`/`NSString*`/`NSNumber*`…）。
JS 侧传错类型时，**JavaScriptCore 会在进入原生校验之前就抛英文 `TypeError`**（例：`Cannot convert primitive to NSDictionary`），
我们的中文错误根本没机会跑。`bridge_guard.js` 在加载时给 33 个原语套一层类型守卫（纯 JS，**热更新即生效**），
把这种错误换成带「参数名 + 期望类型 + 实际类型 + 签名 + primHelp 指引」的自解释串。
> 通用技巧：**桥脚本可以覆盖原生全局**（`main.m` 里那层"点名"包装就是这么干的），
> 所以参数校验、类型守卫这类"外壳逻辑"放 JS 层 → 不用重编 IPA 就能修。

**在设备上直接查文档（不用翻这份文件、也不用到仓库里找 PRIMITIVES.md）**：
```js
primHelp()              // 全部原语速查（标 ✅自解释 / ⚠裸码）
primHelp("iokitMap")    // 单个：参数名+类型+合法范围+返回+常见错误
primErrors()            // 错误约定机读版
primMissing()           // 还欠自解释的桥（诚实清单）
krWhy(-536870206)       // "kIOReturnBadArgument (0xe00002c2) — 参数形状被拒…"
iokitMapTry(conn)       // 扫 memType 0..15，给"哪个可用/都不支持"的定论
```

> ⚠️ 旧版 §11 IOReturn 字典**整张是错的**（名字与 hex 错位）。下表已按 `IOKitReturn.h` 重新生成，
> 并用真机实测交叉验证过 3 个码：`-536870206`=BadArgument、`-536870202`=BadMessageID、`-536870174`=NotPermitted。
>
> **★ 同一张错表还藏在 V3 探针里（V2.2.5 已修，读旧结论要注意）**：`jbV3StructProbe.js` 的 `KR` 表同样错位，
> 且错得危险 —— `0xe00002e2` 旧标 **NotPrivileged**（实为 **NotPermitted = 沙盒门禁**）、
> `0xe00002c7` 旧标 NotReadable（实为 Unsupported）、`0xe00002d2` 旧标 Unsupported（实为 StillOpen）。
> 该探针现在 `krStr()` 改为**优先调用 `krWhy()`**（单一事实源）。**凡是用旧版探针输出得出的 kr 语义结论，都要用 `krWhy()` 复核一遍。**

| 现象 | 原因 | 处置 |
|---|---|---|
| `连不上 ... WinError 10060` / 超时 | 服务没启动 / 不同网段 / 保活被系统回收 | 让用户①开面板点启动 ②确认同一 Wi-Fi ③看灵动岛是否还在显示「监听中」，不在就重点启动 |
| `连不上 ... 10061 拒绝` | 端口不对或服务已停 | 核对端口；面板里看「● 正在监听」 |
| **移动数据 / 热点下连不上** | 拿错了 IP（电脑在 Wi-Fi 却用了热点的 `bridge100`，或反之） | 先 `envNet()`：电脑在哪个网就用哪一类的 `ip`。服务端本就绑 `0.0.0.0`，**不需要改配置** |
| **启动监听报「无可用网络」** | 既没连 Wi-Fi 也没开蜂窝 / 热点 | V2.4.14 起 `envServerStart()` 在 `hasAny=false` 时**拒绝启动**（不静默失败）。先连网或开热点 |
| `HTTP 404 no such route` | 端点拼错 | 只用 `/ping` `/eval` `/submit` `/result` |
| `执行器未注册` | 原生侧 `RYAutorunSetEval` 没跑到 | 让用户先在控制台跑任意一段 JS（会触发注册），再启动 Autorun |
| 返回不是 JSON | 服务被别的程序占用端口 | 换端口（面板改 + `--port` 同步改） |
| `status:running` 满 12 次 | 代码卡住 / 主线程被占 / 弹窗未确认 | 看设备屏幕；把代码拆成小步；避免死循环 |
| App 突然退出（连接中断后重连不上） | 崩了 | ★ **先取崩溃现场**：`readFile("ryconsole_crash.log")`（V2.2.1 起自动记录，含符号栈）。用 `fileAppend` 前先 `fileSize` 确认非空 |
| **`ping` 报 10061 拒绝，但 `ping <iPadIP>` 通** | **App 退出，不是设备重启** | ★ 2026-10-03 实测：一次跑 12 个 syscall（含 csops 45 死亡名单）把 App 打成退出。**先 `ping <IP>` 区分**：TTL=64 响应 = 设备活着，只需重开 RyConsole App；无响应 = 设备重启，要用户手动开机。教训见「安全红线」第 8 条 |
| 监听停了但灵动岛还挂着「监听中」 | App 被强杀（划掉）→ 系统无回调 | 重新打开 RyConsole 会自动清扫；无需重装 |

## 写探针代码的约定

1. **`print()` 就是回传通道**：所有中间信息用 `print(...)` 输出，会收在 `output` 里。
2. **`return` 是结果通道（两种模式一致）**：最后 `return` 的对象/字符串进 `result`。
   - 两种模式的代码都经 engine.js 的 `RYC_RUN`（先全局 `geval`，失败再 `new Function(code)()` 包裹）执行，所以**顶层 `return` 两种模式都合法**（build 65+）。
   - ⚠ **历史版本 ≤ build 64 的远程路径是直接 `evaluateScript` 全局作用域，顶层 `return` 会 `SyntaxError` 整段失败**。若你仍用 build 64，远程模式请改用 `print(JSON.stringify(x))` 把结果打到 `output`/`log`。该问题已在源码修复，下次 IPA 起两种模式完全等价。
3. **探针首行写不写注释都行**（可选）。写的好处：人若正好在看 iPad 的「收到的代码」面板，一眼知道这条在干嘛；
   批量跑多探针时（`// [7/19][JS] iokitMapTry 参数校验`）尤其有用。**单条快探针不必强加** —— 用户明确说过"不一定有人看"，
   别为了形式加一堆。真正硬性的只有：`output` 里能看懂、结果有明确回传（return 或 print 均可，见上）。
4. 代码里可以直接调用**已注册的原生原语**（V2.6.1 起 110+ 个，含元原语；见下节「原生桥清单」）——
   不要凭猜测写 API，**先用清单核对**再写；清单里没有的接口就是没有。
5. **把结果做成 JSON 字符串再回传**（return 或 `print(JSON.stringify(x))`），比返回裸对象更稳（可读、可解析）。远程 ≤ build 64 不支持顶层 return 时务必用 `print`。
6. **单步优先**：一轮一件事。跑得越久越容易触发超时和 panic，也更难定位。
7. **返回值尽量小**：不要 return 巨大的结构，超长输出用 `print` 分段。

### 推荐模板

```js
// 探针模板：结果统一用 JSON 回传
var out = { goal: "探测 XXX", hits: [], errors: [] };
try {
  var conn = iokitOpen("IOSurfaceRoot", 0);
  out.conn = conn;
  if (conn > 0) {
    var r = iokitCall(conn, 0, []);
    out.selector0 = r;
    print("selector 0 -> " + r);
    iokitClose(conn);
  }
} catch (e) {
  out.errors.push(String(e));
}
// ★ 远程 ≤ build 64 不支持顶层 return：改成 print(JSON.stringify(out)); 即可（build 65+ 两种写法都行）
return JSON.stringify(out);
```

## 资源系统（脚本 / 桥 / 资源包 / App，V2.6.0+ 架构）

RyConsole 的「资源」Tab 有**四段**（V2.6.8 起）：**脚本 / 桥 / 资源包 / App**——四者是**并列的独立功能**：
- **脚本**：写 JS、点击运行
- **桥**：动态 JS 能力层，可单独开关、`require()` 加载
- **资源包**：把一批脚本和桥**打包整合**分发（`.rct`）的一种形式，方便整包安装/禁用/删除

V2.6.0 起架构重置：原生能力全部 compiled in main（不再靠运行时 dylib）。桥的功能没变——
它依然能单独开关、依然经 `require()` 加载；只是**随包分发的桥改从资源包目录加载**。
要理解的是「桥从哪来」，而不是「桥被取消了」。

### 四段总览

| 段 | 内容 | 谁能改 | 执行方式 |
|---|---|---|---|
| **脚本** | Documents 根目录下的 `*.js`（非 `bridge_` 前缀、非 engine.js）+ 资源包内 `script/*.js` | GUI 编辑器 / `writeFile` / 资源包 | 点击运行 → engine.js 的 `RYC_RUN` |
| **桥** | 独立的动态 JS 能力层；随包分发的桥放在资源包 `bridge/*.js` | 资源/桥 tab 单独开关；`packBridge` 按包开关 | 每次建 JSContext 时加载启用的桥（V2.6 起从资源包目录读） |
| **资源包** | `.rct` 文件（本质是 zip）解压出的目录，含 `system.json` + `bridge/` + `script/` | 官方源安装 / 导入 .rct / `pack*` 命令 | 见下 |
| **App** 🆕 | 固定的内置 App：MetricMeasurement（非越狱进程监控） | **不可添加**（加号在该段隐藏/提示不可用） | 点击打开全屏窗口；见下 |

### ★ 资源包（.rct）格式与加载规则

```
ResourcePacks/<包key>/                  ← Documents/ResourcePacks/ 下
├── system.json     {name, description, version, builtin}
├── bridge/         *.js 桥脚本（可单独禁用）
└── script/         *.js 普通脚本
```

- `.rct` = **标准 zip**。加载时纯 native 解压（`RYZipExtract`，zlib `inflateInit2(-MAX_WBITS)`，
  **不依赖 `/usr/bin/unzip`**——iOS 上没这个命令）。支持 store/deflate，拒绝路径穿越。
- **安全安装**：先解到临时目录 → 校验 `system.json` 有 `name` → 备份旧包 → 原子替换 → 失败回滚。
  ⇒ **下载/解压失败不会损坏已安装的包**。安装后**自动启用**。
- **所有包（含内置）都可禁用/彻底删除**：删除是真删目录 + tombstone，`ensureBuiltinPacks` 尊重 tombstone
  （删掉的内置包不会在下次启动复活）。
- **桥可单独禁用**；禁用包后其全部桥都不加载。
- 状态持久化：`Documents/.ryc_resourcepack_states.json`。

**内置包（V2.6.1 起两个）**：

| 包 key | 显示名 | 含桥 |
|---|---|---|
| `ryc_safety` | 安全兜底 | `bridge_guard.js`（参数类型守卫） |
| `ryc_standard` | RyConsole标准包 | `bridge_help/info/iokit/net/objc/syscall/ui/xpc.js` + `engine.js`(script/) |

> 曾有第三个「RyConsole标准原语」包（`ryc_meta`，含查询桥 `bridge_meta.js`），已删除——元原语本体
> compiled in main，查询功能已并入 `bridge_help.js` / `primHelp()`。

### 资源包 JS 命令（6 个，V2.6.1）

| 命令 | 签名 | 说明 |
|---|---|---|
| `packList()` | `() → [{key,name,version,enabled,bridges,scripts,bridgeStates}]` | 列出所有包 |
| `packInfo(key)` | `(key) → 上述单项 / {ok:false,error}` | 单包详情 |
| `packSet(key, enabled)` | `(key, bool) → {ok,key,enabled}` | 启用/禁用（含内置包） |
| `packRemove(key)` | `(key) → {ok,key}` | **彻底删除**（高危，进放行表；内置包也不复活） |
| `packBridge(key, bridge, enabled)` | `(key, ".js文件名", bool) → {ok,...}` | 单独开关某个桥 |
| `packImport(path)` | `(本地.rct路径) → {ok,key,name,version}` | 导入本地 .rct（高危，包内 JS 会被加载执行） |

放行表登记：`packRemove` / `packImport` = 高危；其余 = 一般（都进「权限与安全 → 安全」开关列表）。
任何状态变更都会 post `RYPacksChangedNotification`，GUI 资源页即时刷新。

**脚本侧查桥**（资源包加载后这些函数可用）：`primHelp()` 查全部原语（含元原语域），
`metaHelp()` / `metaList()` / `metaFind(kw)` 按能力域查 110+ 元原语——
⚠️ 但 `bridge_meta.js` 已删，这三个函数**不再存在**；元原语帮助统一走 `primHelp()`。

### 官方源（GUI 添加资源包 → 官方源）

- 仓库：`https://github.com/DanMianBenMian/RyConsole`，资源包在 `ResourcePack/` 目录（`.rct` 文件）。
- 版本清单：`ResourcePack/versions.json`（`{"ryc_safety":"1.0","ryc_standard":"1.0"}`）。
- 官方源页面分两次请求：**都用 `api.github.com` 同域**——
  ① `contents/ResourcePack` 列包（取 name/download_url），
  ② `contents/ResourcePack/versions.json` 取 base64 `content` 解码出版本。
  ⚠️ 绝不要改用 `raw.githubusercontent.com`（国内常连不上，版本会显示 `官方 v?`）。
- 按钮三态：无本地包=**安装(绿)**；远端版本更高=**更新(蓝)**；已安装同版本=**已安装(灰)**。
  版本摘自 `versions.json`，按 `x.y` 数值比较。版本清单拉取失败会显示「官方版本未知（清单不可用）」并弹提示，
  **不静默**。
- 下载期间：按钮本身变**环形进度条**（点环=取消）；可同时下载多个包（按包 key 独立管理）；
  离开页面才 cancel 全部。下载完 → 安全安装 → 自动启用 → 发通知刷新 GUI。
- 导入 .rct：GUI「添加资源包 → 导入 .rct」直接开文件选择器，走同一套安全安装。

### 脚本的三处来源与执行

1. **Documents 根目录** `*.js`——GUI 编辑器新建/编辑；`writeFile` 也能写。排除 `bridge_*` 和 `engine.js`。
2. **资源包内** `script/*.js`——随包导入，点资源包详情 → 脚本列表 → 点击运行。
3. **engine.js**——执行引擎本体（可编辑覆盖版），走 `RYC_RUN`；不在资源包体系内（是运行器不是资源）。

脚本回传约定不变：`print()` → `output`，顶层 `return` → `result`。资源包脚本点运行时，
源码经 `NSNotification RYRunScriptSource` 交给主引擎执行（等价于 `RunCode`）。
⚠️ **V2.6.1 修过的坑**：资源包详情是 pageSheet 浮窗，被它盖住的资源页若直接 present 输出页会被系统拒绝
（"Attempt to present while a presentation is in progress"）→ 必须**先 dismiss 浮窗、completion 里再发通知**。
另：脚本源码要按**文件名**从包目录读，别用 `scriptSourcesForPack()` 的数组下标对表格行——
那个函数会跳过空文件导致行号错位。

### ★ 制作并发布一个资源包（Agent 实操流程）

要新增/更新官方资源包，按顺序做（ PowerShell / bash 均可，**纯标准库 zipfile 即可**）：

**1. 建包目录**（本地临时目录，命名 = 包 key，如 `ryc_foo`）：
```
ryc_foo/
├── system.json    {"name":"显示名","description":"简介","version":"1.0","builtin":false}
├── bridge/        bridge_xxx.js  （要随包分发的桥）
└── script/        xxx.js         （要随包分发的脚本）
```
`system.json` 必须有 `name`（校验点），`version` 用 `x.y` 字符串（官方源三态按它比较）。

**2. 打包成 .rct**（本质是 zip）：
```python
import zipfile, json
with zipfile.ZipFile("ryc_foo.rct", "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("system.json", json.dumps(meta, ensure_ascii=False, indent=2))
    for f in bridge_js_files: z.write(f, "bridge/" + basename(f))
    for f in script_js_files: z.write(f, "script/" + basename(f))
```
⚠️ 条目路径**必须是 `bridge/xxx.js` / `script/xxx.js` 相对路径**，不能有绝对前缀或 `..`（App 端拒绝路径穿越）。

**3. 推到 GitHub 官方源**（`DanMianBenMian/RyConsole` 的 `ResourcePack/` 目录）：
- `PUT /repos/DanMianBenMian/RyConsole/contents/ResourcePack/<key>.rct`
  — body：`{message, branch:"main", content: base64(.rct字节), sha: 旧sha(更新时)}`
- 新增包还要更新 `ResourcePack/versions.json`：**content 必须是纯版本字典**
  `{"ryc_foo":"1.0", ...}`，绝不能把 GitHub API 响应对象整个塞进去（会显示 `官方 v?`）。
- 更新版本时把 `.rct` 和 `versions.json` 里的版本号一起改，右侧按钮才会从「已安装」变「更新(蓝)」。

**4. 验证**：官方源页面拉 `contents/ResourcePack` + `contents/ResourcePack/versions.json`，
确认新包出现、版本显示 `v1.0`、按钮态正确。本地可用 `packImport("<.rct路径>")` 走同一套安全安装验证。

> 历史坑：① 版本清单曾错写成 API metadata 导致全显 `v?`；② 曾误用 `raw.githubusercontent.com` 拉版本
> （国内常不通）；③ iOS 无 `/usr/bin/unzip`，App 端已改纯 native zlib 解压，制作端不受影响。
> ④ **raw CDN 缓存脏读**：推了 v1.1 的 .rct 后，用户点「更新」拿到的却是 v1.0 旧包（提示「安装成功 v1.0」，
> 删包重装却正常）——GitHub raw CDN 有缓存窗口。对策：App 下载 .rct 也改走 `api.github.com/contents/...`
> 的 base64 content（与版本清单同域、不经过 raw CDN 缓存层）。制作端推包后建议等几分钟再验收。

### 装桥 / 改桥（桥是独立功能，资源包只是分发方式）

**桥本身是独立功能**：「资源/桥」tab 能单独开关每个桥、有桥总开关，脚本里 `require("bridge_x.js")`
能按需加载——这些都没变。V2.6 只是把**随包分发的桥的来源**从 Documents/bundle 换成了资源包目录：
`loadBridgeFiles()` 遍历所有启用包的启用桥，按包名排序后 `evaluateScript`。所以：

- **单独开关桥**：GUI「资源/桥」tab 的开关，或脚本侧 `packBridge(key, name, false)` 禁用单桥、
  `packSet(key,false)` 禁用整包。两者都有效。
- **改桥内容**：改资源包里的 `bridge/*.js`（重新导入 .rct，或 GUI 进资源包详情 → 桥），然后刷新加载。
- **`ryc_bridge.py` 注意**：V2.6 起 `loadBridgeFiles` 不再扫 Documents 的 `bridge_*.js`，所以旧工具 push 到
  Documents 的桥**不会被自动加载**。老文档里「Documents 同名覆盖 bundle 默认」的描述**已过时**。
- 每个桥顶部仍应写 `var BRIDGE_VERSION="vX.Y (build YYYY-MM-DD)"` 便于版本辨识。

## 原生桥清单（写在探针前先核对这张表）

**下表为 V2.4.x 时代的 81 个原语；V2.6.0 又补了 110+ 个元原语（见本节末「元原语」表）**。全部都已注册为全局函数，版本演进会增减，以设备上 `primHelp()` 为准。每次执行都是**全新 JSContext**（跨轮次变量不保留 → 要状态就落盘）。
安全分级：🟢只读 / 🟡有副作用 / 🔴高危（人工确认）。

### IOKit 内核接口（核心）🟢
| 原语 | 签名 | 说明 |
|---|---|---|
| `iokitEnum` | `() → string[]` | 枚举 IORegistry 服务类名 |
| `iokitOpen` | `(cls, type) → number` | 打开 IOService；**>0 成功**。`-2` 类不存在 / `-3` 类名为空 / `-536870174` 门禁 |
| `iokitCall` | `(conn, sel, inputs[]) → {ret,outputs,ok,error?}` | 标量入参（≤16；非数字项会被忽略并在 `note` 点名） |
| `iokitCallStruct` | `(conn, sel, scalarInputs[], structB64, outSize) → {ret,outputs,outStruct,ok}` | 带 inputStruct / OOL 输出；`outSize` 合法 1..65536 |
| `iokitMap` | `(conn, memType) → {ret,ok,addr?,size?,error?,hint?}` | 内存映射。**失败自带原因+建议**（V2.2.4）；memType 不确定先 `iokitMapTry(conn)` |
| `iokitClose` | `(conn) → number` | 关闭 |
| `bytesB64` / `b64Bytes` | `(arr)/ (b64)` | 字节 ↔ base64 |

### IOSurface 🟡
`iosurfaceProbe()`、`iosurfaceCreate(props)`、`iosurfaceGetID(h)`、`iosurfaceSetValue(h,k,v)`、
`iosurfaceGetValue(h,k)`、`iosurfaceLookup(cid)`、`iosurfaceRelease(h)`

### XPC / 服务 🟡
`xpcLookup(svc)→"REACHABLE"/"NOT_REACHABLE"`、`xpcProbe(svc)`、`xpcSend(svc, selector, payloadJSON)`、`nsxpcProbe(svc)`

### XPC 结构化桥（V2 新增，2026-09-13）🟡
| 原语 | 签名 | 说明 |
|---|---|---|
| **`xpcConn`** | `(svc) → {h}` | 持久连接句柄（事件 handler 已设空块，对端崩溃不会 crash 本进程） |
| **`xpcSendMsg`** | `(h, msgDict, timeoutSec) → reply对象` | 结构化收发：任意嵌套 JS 对象 → xpc_dictionary；reply 递归解析回 JS 对象（uint64 转 0x 十六进制串防精度丢失；深度限 6、每层限 64）。`timeoutSec<=0` 只发不收 → "SENT"；超时 `{err:"timeout"}` |
| **`xpcClose`** | `(h) → "ok"` | 关闭并释放 |
| **`machLookUp`** | `(svc) → {kr, port}` | bootstrap_look_up 原始版：kr=0 成功，port 为 mach 句柄名 |
| `xpcCall`（bridge_xpc.js） | `(svc, msg, timeoutSec)` | 一次性封装：连接→发→收→关，探针最常用 |

### ObjC runtime 万用桥（V2.1 新增，2026-09-13）🔴最高能级
| 原语 | 签名 | 说明 |
|---|---|---|
| **`objc_getClass`** | `(name) → "0x…"` | 类指针句柄（Class 永生，句柄跨轮次稳定） |
| **`sel_registerName`** | `(name) → "0x…"` | SEL 句柄（永生） |
| **`objc_msgSend`** | `(recv, sel, args) → "0x…"` | 万能调用。recv=0x 句柄(0=nil)；sel=名字(自动注册)或 0x 句柄；args 规则：字符串→自动包 NSString、数字→uint64 位槽(BOOL/int/long 位传)、`{hex:"0x.."}`→原始指针、null→nil。返回 x0 的位（nil="0x0000000000000000"） |
| **`objcDesc`** | `(hex) → string` | 回读句柄内容：NSString 原文，其他对象 description |
| `objPtr/lsWorkspace/lsAppInfo/lsOpenURL/lsOpenApp/objCall`（bridge_objc.js） | | LSApplicationWorkspace 驱动套装：单点查询 / 拉起 App / 打开 URL，均无 entitlement 依赖 |
| ❌ **`lsAppList()`** | | **v1.0 实测：一次调用即崩进程**（pid 2078→2099→2102 差分实证）。批量枚举已装应用是雷区，改用 `lsAppInfo('<bundleID>')` 单点查询 |

⚠️ 红线：①只适用整型/指针返回（float/struct 返回方法不适用）②经 msgSend 调 alloc/new/copy 族泄漏 +1（ARC 视 msgSend 返回为 +0）③方法实参超过 7 个不支持 ④接收 completion handler(block) 参数的方法不可调。

### ObjC 安全封装 + 读映射内存（V2.2 新增，2026-09-18）🔴
| 原语 | 签名 | 说明 |
|---|---|---|
| **`objc_msgSendSafe`** | `(recv, sel, args[]) → JSON` | 返回 `{"ok":true,"value":"0x…"}` / `{"ok":false,"error":"…"}`。nil 接收者、坏 selector、参数 >7 都变成可读错误。⚠️ **但它并没有修掉崩溃根因**：源码 `main.m` 里它和裸版一样用 `id ret` 接收返回值 → **任何返回整数的 selector（`count`/`length`/`intValue`/`isEqual:`…）都会被 ARC 当对象指针 retain/release → SIGSEGV**（`@try/@catch` 抓不到信号）。**在修复前，调 objc 桥只挑"确定返回对象 id"的 selector**（如 `defaultWorkspace`、`objectAtIndex:`），避开一切返回标量的 |
| **`memRead`** | `(hex_addr, len) → hex string` | 读 **本进程地址空间**（实现是 `vm_read(mach_task_self(), …)`，main.m 注释明说"只对本进程地址空间有效"）。`len ∈ [1, 65536]`。签名由错误信息自解释：`memRead()`→`[memRead error] null address`；`memRead(h)`→`[memRead error] len must be 1..65536`；越界/未映射→`[memRead error] vm_read kr=N`。实测 `memRead(lsWorkspace(), 64)` 能读出真实 objc 对象头（isa 带 PAC 签名 `0x01000002_0604dd59`）→ **真实读非回显**。⚠️ **它不是内核读原语**：读内核地址只会返回 `kr=2`（KERN_INVALID_ADDRESS），不崩也读不到 |

```js
var WS   = objc_getClass("LSApplicationWorkspace");
var inst = JSON.parse(objc_msgSendSafe(WS, "defaultWorkspace", []));   // {ok:true, value:"0x…"}
if (inst.ok) {
  print("desc: " + objcDesc(inst.value));
  print("dump: " + memRead(inst.value, 64));   // 对象头部（isa / 前几个 ivar）
}
```

### dyld / 符号解析（V2 新增）🟡
| 原语 | 签名 | 说明 |
|---|---|---|
| **`dlopenFW`** | `(path, mode) → {h}` 或 `{err}` | dlopen 私有框架（path 形如 `/System/Library/PrivateFrameworks/Foo.framework/Foo`） |
| **`dlsymAddr`** | `(h, name) → {addr:"0x…"}` 或 `{err}` | 符号地址（已含 ASLR slide）；`h=0` 用 RTLD_DEFAULT 全镜像搜索 |
| `symResolve`（bridge_xpc.js） | `(fwPath, symNames[])` | dlopen+dlsym 一次到位 |

### ★ FFI / C 函数指针调用（V2.3 起；V2.4.23 callPtr 回固定元数）🔴最高能级
> **文档 FFI 入口 = `callPtr`**（固定元数寄存器传参，x0–x7）。两条路径分工：**固定元数 libc（memset/kill/mmap/proc_pidinfo…）与 syscall（number 在 x0、其余参在 x1–x7）走 `callPtr`**；**真变参目标（printf 等未命名实参必须上栈）走 `callVariadic`**；受控 syscall 走 `syscallN`。三者不等价——选错路径会静默错，见下方「变参铁律」。
| 原语 | 签名 | 说明 |
|---|---|---|
| **`callPtr`** | `(addrHex, args[], opts) → {ok,value,...}` | **通用 C 函数指针调用（FFI 主入口）**。addrHex 来自 `dlsymAddr`/`symResolve` 的 `0x…` 串；args 支持：数字 / `"0x.."` 串 / `{hex:"0x.."}` / `{buf:<n>}`（缓冲槽，回传 base64 在 `out.buf0` + `out.bufAddr0`）/ 字符串(`".."`)；`opts={bufSize:n}` 设默认缓冲大小。返回 `value` 是 `0x..` 数字。固定元数寄存器传参（x0–x7），覆盖 memset/kill/mmap/proc_pidinfo 及 syscall（number=x0，其余=x1–x7，均填寄存器无需上栈） |
| **`callVariadic`** | `(addrHex, args[], opts) → {ok,value,variadic:true,...}` | `callPtr` 的变参显式别名；返回的 `-1` 会**附 `errno`**（当场分清 EINVAL/EPERM/ENOENT，不再有"假错误码"）。`{buf:}` 槽额外回传 `out.bufAddr0`（sysctl oldlenp 场景必需） |
| **`syscallN`** | `(number, args[], opts) → {ok,value,syscallNo,...}` | 变参 `syscall` 的**受控入口**：`syscallN(202,[mibHex,2,bufHex,lenPtrHex,0,0])` ≡ `syscall(202,...)`。①号段校验 `0<=number<nsysent`（越界=内核 SIGSYS 杀进程 → 现受控报错不自杀）②`number==45`(csops) 默认拦截（死亡名单，`{allowDead:true}` 显式放行）③经变参通道，实参真正上栈 |
> **★ 变参铁律（V2.4.23 定稿）**：arm64 ABI 下**变参函数的未命名实参必须上栈**，固定元数函数只从 x0–x7 取参。①`callPtr`=固定原型寄存器传参，**用于固定元数 libc 与 syscall**（syscall number 在 x0、其余参在 x1–x7，填寄存器即可）；②`callVariadic`=真变参原型，clang 把未命名实参上栈，**仅用于 printf 这类真变参函数**；③`syscallN`=受控 syscall（号段校验+csops 死亡名单）走变参通道。⚠ **选错路径会静默错**：V2.4.22 曾让 `callPtr` 也走变参 → 固定元数 libc 的 x1–x7 被 va_list 破坏，多参结果错误（`kill(14056,0)` 与 `kill(999999,0)` 返回逐字节相同）。验收：多参固定元数函数用 `callPtr` 应得到不同结果；真变参用 `callVariadic`。
> ```js
> var h = dlopenFW('libSystem.B.dylib').h;
> var sc = dlsymAddr(h,'syscall').addr;
> callVariadic(sc, [74, {hex:page}, 4096, 1]);   // msync 经 syscall：应 ret=0（不再假 EINVAL）
> syscallN(202, [mibHex, 2, bufHex, lenPtrHex, 0, 0]);  // sysctl：失败看 errno 区分 EINVAL/EPERM
>
> **★ FFI 实测坑（2026-09-26 单面本面亲踩，三连崩后钉死）**：
> ① **`callPtr()` 当前 bridge 返回的是 JSON 字符串**（形如 `{"ok":true,"value":"0x228"}`，不是对象）——必须 `JSON.parse()` 后才能取 `.value`；而 `.value` 本身是**十六进制字符串**（如 `"0x228"`），要 `parseInt(v,16)` 转数字。直接 `.value` 会拿到 `undefined` → 全程归零。
> ★ **`{buf:<n>}` 缓冲槽的回传字段名 = `out.buf0`（base64 字节）+ `out.bufAddr0`（地址）**，旧文档写的 `out.bufK`/`bufAddrK` 在 build 44+ **已失效**（v6 实测：读错字段得到 `undefined`→`it=0` 空枚举；改读 `out.buf0` 才拿到真实 `0x…` 迭代器句柄）。`IORegistryEntryGetProperty` 这类 `void* buf, size_t* size` 双指针契约：先 `malloc(4096)` 拿 `vp`、再 `malloc(4)` 拿 `sp` 并 `memWrite(spHex,"00100000")`（size=4096 小端），再 `callPtr(getProp,[entry,key,"0x"+vp,spHex])` 读 `value` 的 kr；**`callPtr` 只回传 kern_return_t，字节本身需另走 `memRead`**（v6 已验证整条路径）。
> ② **`memRead`/`memWrite` 首参要十六进制字符串地址**（如 `"0x16b2730ac"`），传 JS 数字会读/写到错误位置（返回恒定垃圾 `0xAD170000`）。
> ③ **errno 是线程共享变量，成功调用不清零** → 想拿"每次调用的干净 errno"，先 `memWrite(errAddr,'0000000000000000')` 清零再调，调后 `memRead` 读取；否则拿到的是上一次失败的残留。
> ④ **负返回值（`-1`=`0xffffffffffffffff`）经 `>>>0` 会被截断成 0** → 保留原始 `raw` 字符串核对，别只看 `ret`。
> ⑤ **原始 syscall 号绝不要 `callPtr(dlsym('syscall'),[n,...])` 直调**——那是 libc 变参 `syscall()` 包装器，会被固定元数 FFI 破坏（V2.4.22 回归同款）而静默错甚至崩设备；**改用 `syscallN(n, args)`**（走受控变参通道 + 号段校验 + csops 拦截）。只有纯非变参 libc（getpid/kill/mmap/proc_pidinfo…）才用 `callPtr` 直调。
> ```

### 沙盒 / 钥匙串 / 进程（V2 新增）🟡
| 原语 | 签名 | 说明 |
|---|---|---|
| **`sandboxCheck`** | `(op) → {ret, errno}` | sandbox_check **原始返回值**（苹果语义模糊，不解读，探针自行比对） |
| **`keychainProbe`** | `(cls, svc, acct) → {status, exists, stHex}` | SecItem 只查不取不弹框：0=存在可读，-25300=不存在，-34018=缺 entitlement；cls: genp/inet/cert/keys/idnt |
| **`procListPids`** | `() → {n, pids[]}` | proc_listallpids；沙盒内多 EPERM（错误本身即测量结果） |
| **`posixSpawn`** | `(path, argvArr, timeoutMs) → {pid, exit/signal/timeout}` | 沙盒内多被拒（spawn 错误码原样回传）；timeoutMs≤30000，超时不 reap（僵尸进程表可见=信号） |
| `keychainScan` / `sandboxScan` / `machScan`（bridge_xpc.js） | 批量版 | 多 service/op/service-name 一把梭出矩阵 |

### 网络 🟡
| 原语 | 签名 | 说明 |
|---|---|---|
| **`httpRequest`** | `(opts) → JSON` | **同步 HTTP(S)**：`{url,method,headers,body,timeout}` → `{ok,status,body,len,error}`。调 AI 后端/局域网服务首选 |
| `tcpConnect` | `(host, port) → "OPEN"/…` | 单端口（0.3s 超时） |
| `tcpScan` | `(host, start, end)` | 端口段扫描 |
| `tcpSend` | `(host, port, hexPayload)` | 原始 TCP（payload 是 hex） |
| `canOpenURL` / `openURL` / `installIPA`🔴 | | scheme 可达性 / 打开 URL / itms-services 安装 |

### 设备与系统 🟢（`runCommand` 是 🔴）
`appInfo()`、`getPid()`、`getEntitlements()`、`sysctlGet(name)`、`getPasteboard()`、`setPasteboard(s)`、`runCommand(cmd)`🔴

### 环境与网络（V2.4.13 新增）🟢（`envReset` 是 🟡）

| 原语 | 签名 | 说明 |
|---|---|---|
| **`envState()`** | `() → JSON` | **环境快照**：`{clean, uid, euid, gid, egid, pid, groups[], ip, interfaces[], net, hasNetwork, serverRunning, sharedMapCount, batchUsed, batchActive, slotNonZero, reasons[]}`。`clean:true` = 无残留（共享字典空 / 无竞态批次 / 原子槽全零）。★ **V2.4.15 起「服务端运行中」不算污染**（它是工作台不是残留——旧版把它算进 clean，导致开着监听就永远显示不干净）；脏的时候 `reasons` 逐条列出污染原因 |
| **`envReset(stopServer?)`** | `([bool]) → JSON` | **原地复位环境**：清共享字典、16 个原子槽归零、回收全部竞态批次（销毁闸锁、清零 done/guarded/taken、置空 results）。★ **V2.4.15 起默认不停服务端** —— 监听是工作台，重置只清残留，**电脑端连接不断**；要停就 `envReset(true)`（或用环境页网络段的开关）。返回 `{ok, recycledBatches, sharedMapCleared, slotsZeroed, serverStopped, serverKeptRunning, serverWasRunning, note?}`。**环境被探针搞脏时先跑它，不要重启 App** |
| **`envIP()`** | `() → [{if, family, ip, kind}]` | 枚举**全部**接口 IP（IPv4/IPv6），每项带 `kind` 归类（wifi/hotspot/cellular/vpn/other） |
| **`envNet()`** | `() → JSON` | ★ **分类端点**：`{wifi?, hotspot?, cellular?, hasAny, all[]}`。**没有的那一类不出现** —— 没连 Wi-Fi 就没有 `wifi` 键，没开蜂窝就没有 `cellular` 键；`hasAny:false` = 网都没有 |
| **`envServerStart(port)`** | `(port) → JSON` | 起服务并回 `{ok, port, ip, urls[]}`；`urls` **按类各给一条** `{kind, if, ip, url}`。**`hasAny=false`（无网络）时直接返 `{ok:false, error:"无可用网络…"}`，不启动监听**；`ip` 是主地址，Wi-Fi 优先 |
| **`envServerStop()`** | `() → string` | 停服务 |
| **`envServerStatus()`** | `() → JSON` | 同 `/ping` 的服务端状态（`running` / `port` / `lanIP` …） |

**★ 该连哪个地址（V2.4.14）**：服务端绑 `0.0.0.0`，所以 **Wi-Fi 与热点/蜂窝是同时可达的** ——
不需要任何配置，也不需要在两者之间"切换"。一行拿全：

```js
print(JSON.stringify(envNet()));
// {"wifi":{"if":"en0","ip":"192.168.1.5"},"hotspot":{"if":"bridge100","ip":"172.20.10.1"},
//  "cellular":{"if":"pdp_ip0","ip":"10.x.x.x"},"hasAny":true,"all":[...]}
```

- **电脑在同网段 Wi-Fi** → 用 `wifi.ip`（`en0`）
- **电脑连的是 iPad/iPhone 的个人热点** → 用 `hotspot.ip`（`bridge100`，一般 `172.20.10.1`，电脑拿到 `172.20.10.2+`）
- **设备自己走蜂窝移动数据** → `cellular.ip`（`pdp_ip0` / `ipsec0`）。注意蜂窝地址常被运营商 NAT，
  电脑要连上通常得**连到设备的热点**，那时用 `hotspot.ip`
- **没有的那一类就不出现** —— 看到几个键就有几条路可走；`hasAny:false` = 网都没有

**★ 复制地址（V2.4.17 起是弹窗选）**：主界面按钮已从「复制 IP」改名「**复制地址**」，点一下弹窗列出
Wi-Fi / 个人热点 / 蜂窝各自的地址，**选哪条复制哪条**（只有一条时直接复制、不弹窗）；
未启动监听时不给地址（避免复制到连不上的 URL）。
另外**环境页网络段点某条端点也能直接复制**那条地址，不用回主界面。
> 复制内容是 `http://<ip>:<port>`（URL，不是纯 IP）；`--host` 之类的参数请自己取 IP 部分。

> ⚠️ **优先级 Bug 修了两次才修对（V2.4.14 → V2.4.16）**：
> - V2.4.14 以为把 `bridge100` 挪到后面就行，**其实没生效** —— 取值循环是"扫一遍 `getifaddrs`，
>   看谁在优先级名单里就返回"，**实际按的是接口枚举顺序**；`bridge100` 若排在 `en0` 前，照样命中热点。
> - **V2.4.16 才是真修**：改成**外层按优先级遍历接口名、内层找同名接口**，优先级才真正落地。
>
> 结论：主地址 **Wi-Fi 优先**（`en0/en1 → bridge100 → pdp_ip0/ipsec0`），热点只在没 Wi-Fi 时才当选。
> 但**别只依赖主地址** —— 用 `envNet()` 拿全部分类端点最稳（Autorun 面板 V2.4.16 起也是全部列出）。

**★ 环境脏了不要重启 App**：竞态批次没回收、共享字典涨了、原子槽非零 ——
这些以前只能杀进程重开。现在 `envReset()` 原地复位。

> ⚠️ **V2.4.15 设计修正（半自动友好）**：`envReset()` **默认不停服务端**。
> 旧实现无条件 `RYAutorunStop()`，会把电脑端连着的监听一起掐断 —— 每次重置都要重连、
> 面板要重新点启动，工作流被反复打断。现在**监听是工作台、重置只是扫垃圾**，二者解耦：
> ```js
> envReset()        // 只清残留，监听与电脑端连接保持不断 ★ 默认
> envReset(true)    // 连监听一起停（真要停时才用）
> ```
> 同理，`envState().clean` **不再把"服务端运行中"算作污染** —— 否则"开着监听就永远不干净"，
> 还会诱导你去重置。判断环境要不要清，只看 `reasons`（共享字典 / 竞态批次 / 原子槽）。

### 文件（相对路径基于 Documents；`/` 开头为绝对路径）🟡
| 原语 | 说明 |
|---|---|
| `readFile(path)` | 失败返回 `[readFile error] …` |
| `writeFile(path, content)` | **整文件覆盖** |
| **`fileAppend(path, content)`** | **追加**——跨轮次 checkpoint 唯一手段 |
| `fileExists(path)` / `fileSize(path)` / `fileDelete(path)` | 存在性 / 字节数 / 删除 |
| `listDir(path)` / `mkdir(name)` | 目录列表 / 建目录 |

### 时间与控制
| 原语 | 说明 |
|---|---|
| **`now()`** | → `{wall, mono}`；测耗时用 `mono`（单调、不跳变） |
| **`sleep(ms)`** | 阻塞休眠（上限 120s）。**限速/间隔专用**（JSC 没有 setTimeout） |
| `print(...)` | 回传通道 |
| `require("bridge_x.js")` | 动态加载桥库（改 JS 不用重编 IPA） |

### 桥库函数（`RyConsoleScripts/*.js`，随 bundle 加载）
- `bridge_iokit.js`：`jbIokitEnum()`、`jbProbeIOKit(...)`、`jbIokitVerdict(...)`、`jbV3Battery()`、`jbV3Report()`、`jbV3MethodCall(...)`、**`iokitMapTry(conn,types?)`**、**`krName/krHex/krWhy/krHint`**
- **`bridge_guard.js`（V2.2.5 新增）**：`installGuards()` —— 给 33 个原语套**类型参数守卫**，把 JSC 英文 `TypeError` 换成自解释串（热更新即生效，不用重编）

### ★ 装桥 / 改桥：一条命令（V2.2.5，不用重编 IPA）

> ⚠️ **V2.6 起随包分发的桥从资源包目录读**，此节"Documents 覆盖 bundle 默认"的机制对 V2.6+ 不再生效——
> `ryc_bridge.py push` 写进 Documents 的 `bridge_*.js` 不会被自动加载。桥功能本身仍在（资源/桥 tab 单独开关 +
> `require()` 加载），只是分发来源变了。新规则见上文「资源系统 → 装桥/改桥」。本节保留供老版本（≤2.5.x）设备参考。

（老版本）桥是动态层：**Documents 的同名文件优先于包内默认**。所以改桥 = 写进 Documents。
用 `RyConsole/tools/ryc_bridge.py`（纯标准库）：

```bash
python tools/ryc_bridge.py <iPadIP> list         # 谁在用 Documents 覆盖 / 谁用包内默认 / 两边字节数
python tools/ryc_bridge.py <iPadIP> versions     # ★ 设备上**实际加载**的每个桥版本（各桥自报 RYC_BRIDGES）
python tools/ryc_bridge.py <iPadIP> push bridge_xpc.js     # 装/改单个桥（写完回读校验字节数）
python tools/ryc_bridge.py <iPadIP> pushall                # 本地 RyConsoleScripts/*.js 全推
python tools/ryc_bridge.py <iPadIP> get bridge_objc.js     # 把设备当前生效源码拉回来（含包内默认）
python tools/ryc_bridge.py <iPadIP> rm bridge_xpc.js       # 删覆盖 → 回落包内默认
python tools/ryc_bridge.py <iPadIP> check                  # 总览：连通/覆盖数/版本/崩溃日志大小
```

**排查"改了没生效"就靠这三条**：`versions`（在跑哪版）→ `list`（有没有 Documents 覆盖、和包内差多少）→ `get`（把设备上真正在跑的那份拉回来比对）。

**约定**：每个桥顶部 `var BRIDGE_VERSION="vX.Y (build YYYY-MM-DD)"` + `RYC_BRIDGES["bridge_x"]=BRIDGE_VERSION;` + 末尾 `print("[bridge_x] 已加载: …")`。缺版本号就无法判断设备跑的是哪版（V2.2.5 已把 8 个桥全补齐）。
- **`bridge_help.js`（V2.2.4 新增）**：**`primHelp(过滤词?)`**、**`primErrors()`**、**`primMissing()`** —— 设备上的原语说明书，写探针前先问它
- `bridge_info.js`：`dumpIdentity()`、`dumpEntitlements()`
- `bridge_net.js`：`scanCommonPorts(host)`、`httpGet(host,port,path)`、`hexEncode(str)`
- `bridge_ui.js`：`enumSchemes()`
- `bridge_objc.js`：`objPtr(hex)`、`lsWorkspace()`、`lsAppList(offset,limit)`、`lsAppCount()`、`lsAppListInfo()`、`lsAppInfo(bid)`、`lsOpenURL(url)`、`lsOpenApp(bid)`、`objCall(hex,sel)`
- `bridge_xpc.js`：`xpcCall(svc,msg,timeout)`、`machScan(names)`、`symResolve(fw,syms)`、`keychainScan(services)`、`sandboxScan(ops)`、**`machKrWhy(kr)`** ｜ `jbV3StructProbe.js`：`zeroStructB64(n)`、`krStr(code)`、`log(...)`

### ★ 必带：IOReturn 错误码字典（回喂给 AI 时用）

```js
// 建议直接用桥里的 krWhy(kr) / krName(kr) / krHint(kr)（bridge_iokit.js）
var IOKIT_KR_HEX = {
  "e00002bc": "kIOReturnError",            "e00002bd": "kIOReturnNoMemory",
  "e00002be": "kIOReturnNoResources",      "e00002bf": "kIOReturnIPCError",
  "e00002c0": "kIOReturnNoDevice",         "e00002c1": "kIOReturnNotPrivileged",
  "e00002c2": "kIOReturnBadArgument",      "e00002c3": "kIOReturnLockedRead",
  "e00002c4": "kIOReturnLockedWrite",      "e00002c5": "kIOReturnExclusiveAccess",
  "e00002c6": "kIOReturnBadMessageID",     "e00002c7": "kIOReturnUnsupported",
  "e00002c8": "kIOReturnVMError",          "e00002c9": "kIOReturnInternalError",
  "e00002ca": "kIOReturnIOError",          "e00002cc": "kIOReturnCannotLock",
  "e00002cd": "kIOReturnNotOpen",          "e00002ce": "kIOReturnNotReadable",
  "e00002cf": "kIOReturnNotWritable",      "e00002d0": "kIOReturnNotAligned",
  "e00002d1": "kIOReturnBadMedia",         "e00002d2": "kIOReturnStillOpen",
  "e00002d5": "kIOReturnBusy",             "e00002d6": "kIOReturnTimeout",
  "e00002d8": "kIOReturnNotReady",         "e00002da": "kIOReturnNoChannels",
  "e00002db": "kIOReturnNoSpace",          "e00002e2": "kIOReturnNotPermitted",
  "e00002e6": "kIOReturnUnsupportedMode",  "e00002eb": "kIOReturnAborted",
  "e00002f0": "kIOReturnNotFound"
};
// 常用有符号值：BadArgument -536870206 / BadMessageID -536870202 / Unsupported -536870201 /
//              NotPrivileged -536870207 / NotPermitted -536870174 / NotOpen -536870195 / NoSpace -536870181
function kr(c) {
  var n = (typeof c === "string" && /^0x/i.test(c)) ? parseInt(c, 16) : Number(c);
  return IOKIT_KR_HEX[((n >>> 0).toString(16)).padStart(8, "0")] || ("unknown(" + c + ")");
}
```

### 保活与灵动岛（V2.2；只在监听期间生效）🟡
| 原语 | 签名 | 说明 |
|---|---|---|
| **`keepAliveStatus()`** | `() → string` | 一行状态，形如 `保活: 开(音频√ 重启0 续期12)` |
| **`keepAliveInfo()`** | `() → JSON` | `{active, reason, audioPlaying, audioRestarts, bgTaskRenewals, background, status}` |
| **`liveActivityStatus()`** | `() → JSON` | `{available, active}` —— 灵动岛实时活动是否被系统允许 / 当前是否在跑 |

- 保活**由 Autorun 监听开关驱动**：`autorunStart` 自动开、`autorunStop` 立刻释放；JS 只能查不能改。
- 机制：静音（≈-78 dBFS）音频循环 + `beginBackgroundTask` 每 8s 无限续期 + 8s 脉冲自愈（被通话/录音抢走音频会话后自动要回）。
- 效果：**监听期间可切后台 / 锁屏**，电脑端仍能连；灵动岛 / 锁屏实时活动显示「监听中」+ 天线图标 + 端口 + 连接数 + 已运行时长，每次 HTTP 命中都会刷新连接数。
  - 注意：灵动岛**紧凑态只显示一个图标**（V2.2.1 起，为避免"强开灵动岛"被双元素撑变形）；端口/连接数在**展开态**与锁屏横幅里看。想验证数字刷新，让用户点开灵动岛或看锁屏。
- 限制（诚实）：低电量模式、系统回收压力、录音占用仍可能中断。**判断"还活着"只认 ping**，不要只看灵动岛在不在。

### ★ 元原语（V2.6.0 新增，110+ 个，compiled in main）🟢/🟡/🔴

V2.6.0 架构重置：所有能力 compiled in main（不再靠运行时 dylib），按 12 个能力域注册为全局函数。
表中安全分级：🟢只读 / 🟡有副作用 / 🔴高危（进放行表，调用前确认）。

| 域 | 代表原语（完整名单用 `primHelp()` 查） |
|---|---|
| **POSIX fd** 🟡 | `posixOpen/Close/Read/Write/Lseek/Stat/Fstat/Mkdir/Rmdir/Unlink/Rename/Fcntl/Ioctl/Dup/Pipe/Poll/Mmap/Mprotect/Msync/Madvise/Access/Chmod/Readlink/Realpath/Truncate/Ftruncate/Fsync/Pread` |
| **跨进程** 🔴 | `taskForPid/taskRead/taskWrite/taskInfo/taskThreads/taskSuspend/threadSuspend/threadState/machPortInfo/procInfo` |
| **信号/线程** 🔴 | `sigRaise/sigMask/sigPending/pthreadSelf` |
| **元数据** 🟢 | `xattrList/xattrGet/xattrSet/statfs/flock` |
| **网络** 🟡 | `socketOpen/Connect/Send/Recv/Opt`、`getifaddrs`、`dnsResolve` |
| **时间调度** 🟢 | `clockGetTime/machAbsoluteTime/nanosleepNative/schedControl/schedYield` |
| **运行时** 🟡/🔴 | `dyldImages/dyldSymbol/dladdr/objcClassList/objcMethods/objcIvars/objcProps/objcSetImpl🔴/objcNewClass🔴` |
| **JIT** 🔴 | `jitProtect/jitSupported/mmapJIT` |
| **编码加密** 🟢 | `hexDecode/cryptoHash/hmac/randomBytes/plistRead/plistWrite` |
| **系统信息** 🟢 | `sysctlByName/hostInfo/vmStat` |
| **半自动化** 🟢 | `watchFile/captureState` |
| **资源包** 🟢/🔴 | `packList/packInfo/packSet/packBridge`、`packRemove🔴/packImport🔴`（详见「资源系统」章节） |
| **诊断** 🆕 🟢 | `mmProcesses({search,sort,limit})` 只回进程数据不开 GUI；`mmOpen`(GUI)/`mmClose`/`mmMinimize`/`mmStatus`（V2.6.8，详见下文） |

- **所有元原语返回结构化对象**：成功 `{ok:true,...}`，失败 `{ok:false,error,errno?}`——不用猜裸码。
- **地址参数要用十六进制字符串**（`0x…`），如 `memRead/memWrite/taskRead` 的地址；传数字会读错位置。
- `metaHelp/metaList/metaFind` 这三个查询函数（`bridge_meta.js`）**已删除**（V2.6.1），元原语帮助统一用 `primHelp()`。
- 放行表：跨进程/信号/JIT/`objcSetImpl`/`packRemove`/`packImport` = 高危；其余 = 一般。

### 资源包命令速查（V2.6.1）

```js
packList()                          // 列出所有包（含内置）
packInfo("ryc_standard")            // 单包详情：桥/脚本列表 + 各桥开关状态
packSet("ryc_safety", false)        // 禁用包（含内置；下次启动不复活除非 packSet true）
packBridge("ryc_standard", "bridge_help.js", false)  // 单独禁用一个桥
packRemove("ryc_standard")          // 🔴 彻底删除（内置包也不复活）
packImport("/Documents/foo.rct")    // 🔴 导入本地 .rct（先校验+原子替换，失败不损坏已有包）
```

### 没有的能力（别浪费时间找）
`setTimeout/setInterval`（用 `sleep`）、跨执行保留变量（落盘）、返回 `float`/`struct` 的方法（msgSend 只取整型/指针寄存器）、
block 参数方法、开放 Keychain 明文（`keychainProbe` 只做读探测）、
**内核内存 / 页表**（`memRead` 实现是 `vm_read(mach_task_self())`，只能读**本进程**映射；读内核地址返回 `kr=2` KERN_INVALID_ADDRESS —— 不崩，但也读不到）、
永久后台常驻（保活是"极大延长"不是豁免）。

## 「权限与安全」面板（V2.4 起；V2.4.13 扩为 4 个选项卡）

这是 App 内**给人看**的界面，跟电脑端执行互不依赖，但排查环境/权限问题时很好用：

| 选项卡 | 内容 |
|---|---|
| ① 权限诊断 | **V2.4.13 起完全动态**：不再写固定表单，运行时枚举本机**真实存在**的 entitlement 键（内嵌段键 ∪ 已知键描述表）；签名层（SecTask）与内嵌段两处分叉会标 ⚠；能力项（沙盒 / IOKit / Mach / dyld / spawn / 钥匙串 / 灵动岛）逐项实测。**表单只承载"这个权限是干什么的"描述，不再硬编码检测结果** |
| ② 安全 | 命令开关（默认全启用）；关掉的命令被调用时会先向用户确认，拒绝 = 回给 AI「权限请求驳回」 |
| ③ 日志 | 高危 / 一般调用计数 + 可筛选列表 |
| ④ **环境**（V2.4.13 新增，V2.4.14 改网络段） | 身份（UID / EUID / GID / EGID / PID / **所在组数组**）+ 环境是否干净（脏则列出 `reasons`）+ **一键重置**；网络段**按类各一行**（Wi-Fi / 个人热点 / 蜂窝，**没有的那一类不显示**），启动后每行各自给出 `http://<该类IP>:8899/ping`；**无网络时开关置灰、不给启动** |

> 面板「环境」页 = `envState()` 的可视化；重置按钮 = `envReset()`。

## 安全红线（不可由被执行的代码自行决定）

1. **只对自有设备**运行；不碰他人设备。
2. **只读优先**：默认只发查询类调用；写/擦除类 selector 需人工确认。
3. **一轮一事、留间隔**：连续失败就停，不要猛跑。
4. **危险面留人工**：AI 负责「提候选 + 跑 + 读结果」，破坏性的那一步由人决定。
5. **先确认设备上无不可替代数据**（这台 iPad 是唯一研究设备时尤其重要）。
6. 发现漏洞走**负责任披露**，不武器化。
7. **🚨 绝不扫 syscall 号段**（2026-09-30 两次重启事故，血泪红线）：`syscallN(n,…)` 的「号段校验」只挡**越界号**
   （`n >= nsysent`），**挡不住"号合法但特权"** —— 363–372 落在 `pmap_*` / `pmap_load_trust_cache` 那类
   特权系统调用区，合法号打过去 = **内核 panic → 设备重启**（用户态 `crashGuard` 拦不住，文档明确列为边界外）。
   后果：服务端随 App 一起没 → 用户要手动重启设备，研究进度白丢。
   **只对"已确认安全"的单个号做一次调用**；想知道 nsysent 边界，看 `/ping` 或换静态侧推（读 kernelcache 的
   `sysent` 表长度），不要在设备上盲扫。
8. **🚨 探针必须分级投放**（同次事故后钉死）：一次执行只做一类事，且**先跑最小安全级**（纯只读、无 FFI、
   无 syscall、调用数 <20、秒级返回），拿到干净结果再往上一级。禁止一次提交「枚举 + FFI + 6 万次调用轰炸」
   的全量脚本 —— 一旦中途崩，前面跑出来的东西连带全丢，还得用户手动重启。
   ★ **2026-10-03 再钉一条：errno trace 也算「破坏性操作」**。想拿多个 syscall 的 errno 时，
   **必须一条探针只测 1 个 syscall**（提交 → 等结果 → 下一条），不要写成一个循环跑 N 个。
   实测：一次跑 12 个 syscall（含 `csops(45)` 死亡名单）⇒ **RyConsole App 直接退出**，
   已跑出的结果全丢。反例：`getpid(20)` 单条 秒回，安全。
   ★ **单条也会崩（2026-10-03 实测）**：`minherit(109)` 单独一条就把 App 打出退出（设备正常、ping 通）。
   ⇒ **逐个 syscall 建黑名单**：某号崩过一次就标记不再重试，换下一个。
   **安全实测过的号**（β2 / v2.4.26）：`20`(getpid, 秒回) `67`(sigprocmask, EPERM) `148`(kdebug_typefilter, KERN_SUCCESS 放行)。
   **已知崩 App 的号**：`45`(csops, 本来就在死亡名单) `109`(minherit)。
   **★ Mach trap 不在 dylib 符号表**：`dlsymAddr(h,'task_self')` 返回 `{err:"symbol not found"}`
   （Mach trap 是内核 trap 不是 libc 导出符号）。要测 mach 层**直接 `syscallN(26)`**。
   ⚠ **`dlsymAddr` 失败时返回的是对象 `{err:...}` 而非字符串** —— 直接当 addrHex 传给 `callPtr`
   会报 `[callPtr error] addrHex is required, got undefined`。取址要写 `(typeof r==='string') ? r : (r.addr||r.value)`。
   **★ 可复用的多层对照探针**：`probes/p4_mig_layer.js`（一次跑 5 个号跨 unix/mach 两层对照，App 存活）。
9. **🚨 绝不手调 `malloc` 拿 FFI 缓冲**（2026-10-03 实测 SIGABRT）：
   `callPtr(dlsymAddr(h,'malloc'), [8])` ⇒ **signal 6 @ callPtr**（兜底拦下，进程存活但 `guardDegraded=true`
   环境被掀脏，必须 `envReset()` 复位）。正确做法：用 `callPtr` 的 **`{buf:<n>}` 槽机制** ——
   args 里传 `{buf:4096}`，回传读 **`out.buf0`（base64 字节）+ `out.bufAddr0`（地址）**
   （⚠️ 旧文档写的 `out.bufK`/`bufAddrK` 在 build 44+ **已失效**）。
10. **无参固定元数函数用 `callPtr`，不是 `callVariadic`**：`callVariadic(__error, [])` 会被拒
   （`变参调用至少 1 个实参`）。`__error()` / `getpid()` 这类无参的走 `callPtr(addr, [])`。
11. **★ errno 的正确读法（2026-10-03 实证，踩了 3 轮才对）**：
   - **首选：`syscallN` 自带 errno** —— 但**这个字段时有时无**（2026-10-03 实测：67/148 那轮有，
     20/24/26/67/148 那轮全没有，只有 `ret:-1`）。⇒ **必须同时手工读一次 `__error()` 兜底，两者不一致时以手工为准。**
     例：`syscallN(67,[0,0,0])` → `{"ok":true,"value":"0xffffffffffffffff","ret":-1,"errno":1,"syscallNo":67}`
   - **需要手工读时注意：`__error()` 返回的是 `int*`（TLS 变量地址），不是 errno 值本身**。必须**二级解引用**：
     ```js
     var p = JSON.parse(callPtr(dlsymAddr(h,'__error').addr, [])).value;  // ← 变量地址，如 "0x16fc9f0ac"
     var m = memRead(p, 4);   // 小端 4 字节才是 errno
     var le=""; for (var i=3;i>=0;i--) le += m.substr(i*2,2); parseInt(le,16);
     ```
   - ⚠ **典型错误（我踩过）**：直接 `memRead(dlsymAddr(h,'__error').addr, 8)` —— 那是**函数入口的指令字节**
     （读出来 `68d03bd5 080540f9` = `stp x0,x29;[sp,#-8]` 之类的序言），会得到 4181722376 这种垃圾值。
     **判据：读出来像指令不像小整数（如 0..4096），就是读错地方了。**
   - **清：`memWrite(p, "00000000")` 每次调用前做** —— 实证读到过历史残留，**errno 是线程共享变量、成功调用不清零**。
   - 负返回值经 `>>>0` 会截断成 0，保留 `raw`/`ret` 字段核对。
   - **每次执行是全新 JSContext ⇒ `__error()` 返回的指针每次都变，不能跨轮缓存。**


## V2.6.x 桥修复史 + 内嵌 MetricMeasurement（写 FFI/回调探针前必读）

### 一、桥缺陷修复链（论坛帖 #26–#29，全部真机验收）

| 版本 | 帖子 | 缺陷 / 能力 | 修法（要点） |
|---|---|---|---|
| V2.6.4 | #26 | PAC 签名指针经 hex 往返丢签名 → CF/ObjC 对象返回后解引用必崩 | 新增对象句柄原语 `objHandle/objHandleCall/objHandleState/Drop/Drain`：原生表保存**原始 id**，JS 只拿整数句柄（仅无参 selector） |
| V2.6.4 | #27 | 桥缺「JS 函数 → C 回调」，mmapJIT 分发证书沙盒 EPERM | `callbackAddr('generic')`/`callbackState`/`callbackReset`：固定原生 C 函数（8 参通用）+ volatile slot[8] + 原子 fired 计数；**不做任意 JS→C 回调** |
| V2.6.5 | #28 | CGPDFScanner 操作数栈只在回调体内有效，回调外 PopString 恒 0x0 | `callbackPopArm(1)` + 回调内 `CGPDFScannerPopString`（dlopen CoreGraphics + dlsym）+ `callbackPop()` 读回；arm 默认关，保护假参测试 |
| V2.6.6 | #29 | callPtr 多参数传参挂起（帖子误判为 PAC x1/x2，**真因是对象生命周期**） | callPtr 返回值纳入 V2.4.33 存活表；新增 `objcLiveHandleRetainMaybeSigned` 先 `ptrauth_strip` 再 retain（callPtr cast 成 uintptr_t(*) 编译器不 strip） |
| V2.6.7 | #29 回帖 #50 | V2.6.6 引入 void 返回函数回归（CFDictionarySetValue/RemoveAllValues 挂起） | `opts {void:true}` / `{keep:false}` 跳过返回值 retain；默认仍保活 |

**写探针时的硬约束（从这些坑里来的）**：
- `objHandleCall` 只支持**无参 selector**（`length`/`count`）；带参链式仍走 `callPtr`
- `callbackPop` 必须先 `callbackPopArm(1)` 再跑 CGPDF 扫描；`callbackReset` 会同时清 armed 和 pop
- `callPtr` 返回**对象**后要继续用：V2.6.6+ 自动保活到本轮 eval 结束（标量自动跳过）；
  Void 返回的目标（CFRelease / CFDictionarySetValue / CFArrayRemoveAllValues 等）**必须**传 `{void:true}`：
  ```js
  callPtr(CFDictionarySetValue, [{hex:d},{hex:k},{hex:v}], {void:true});
  ```
- **不要**给 callPtr 加 `ptrauth_strip`（源码里没有那套东西，凭空加会破坏正常数据指针）

### 二、内嵌 MetricMeasurement（V2.6.8，非越狱全进程监控）

**来源**：上游 `abooodix0/SysMetricMeasurement`（CocoaTop 风格，iOS 26.0–27.2.1）。
**原理**：`dlopen` 私有 `MetricMeasurement.framework` → `MXMProxyServiceManager` 触发 1 秒性能
trace → 从 trace 解析进程表。**不走 task_for_pid**（沙箱封死），所以非越狱能看到全进程。
App Store / 侧载普通监控 App 做不到这点——它们只能看整机 CPU/内存。

**形态**：patch 成 dylib，导出两个 C 函数：
- `MetricMeasurementCreateViewController()` → `UIHostingController`（GUI 用）
- `MetricMeasurementProcessesJSON()` → 同步跑 trace 回进程 JSON（CLI 用）

dylib 以 base64 存在 RyConsole 仓库 `RyConsole/assets/`，云构建 workflow 解码写入
`.app/MetricMeasurementDylib.dylib`，**随主 IPA 同一签名链 → AMFI 不弹第三方库检查**
（单独 dlopen 外部第三方 dylib 才会被拦）。

**资源页「App」段**：固定一项 MetricMeasurement，加号在该段隐藏（点了提示不支持添加）。
- 点击 → 全屏窗口，顶部类 Mac 红绿灯（**只有黄=最小化、红=关闭**）
- 黄（最小化）→ 窗口隐藏但 App 继续跑（保持保活/连接），顶层出现**可拖拽的诊断悬浮球**
  （`stethoscope` 图标），点球恢复窗口
- 红（关闭）→ 窗口 + 悬浮球全拆掉

**CLI 命令（★ 只回数据，不弹 GUI）**：

```js
mmProcesses()                                  // 全部进程
mmProcesses({search:'SpringBoard'})            // 名称/路径模糊匹配
mmProcesses({sort:'-mem', limit:10})           // 按内存降序取前 10；sort 可选 mem|cpu|pid|threads，前缀 - 降序
mmOpen()                                       // ★ 唯一开 GUI 的命令
mmMinimize() / mmClose() / mmStatus()          // 窗口控制 / 查询 dylib 是否已加载
```

回传：`{ok:true, count, total, processes:[{pid,ppid,uid,name,path,mem,cpuUser,cpuSys,threads}]}`。
`mmProcesses` 是**同步阻塞**调用（内部等 trace 的 semaphore），trace 约 1 秒、超时 10 秒；
**别在 3 秒轮询窗口里高频调**，一次一条即可。

**独立工具**（不嵌入时）：`RyConsole-v2.6.8.ipa` 云构建同样产出 MetricMeasurement 独立 IPA
（仓库 `DanMianBenMian/MetricMeasurement`，workflow `metricmeasurement-build.yml` / `metricmeasurement-dylib-build.yml`，
用 `swiftc -emit-library` 直编 dylib，不走 xcodegen）。

### 三、发布规矩（血泪：每个版本都漏改过）

1. **版本号**：`project.yml` 是单一事实源（semver + build 号），当前 **2.6.8 / build 91**。
2. **IPA 云构建**：`console-build.yml`（macos-26 明确标签，不用浮动的 macos-latest）；
   `CODE_SIGN_IDENTITY="" CODE_SIGNING_ALLOWED=NO` 编未签名包；dylib 靠 Embed 步骤解码塞入。
3. **发布四件套必须同步**：Release（tag+asset）→ README 版本行 + 更新说明 →
   **主页下载链接 + 版本文字 + 内嵌更新日志** → 独立 changelog.html。
4. **⚠️ 主页有三个措辞，全都要改**（历史上每处都漏过）：
   - `当前版本 V2.6.x`（下载卡片）
   - `最新版 V2.6.x`（弹窗副标题前半句）
   - **`当前最新 <b>V2.6.x</b>`**（弹窗副标题后半句）—— 这个最隐蔽，从 V2.6.3 起连续 5 版没改
   - 独立页 changelog.html 也有自己的 `当前最新：<b>V2.4.34</b>`（同样漏过）
   ⇒ **每次发布后跑全链路验证**：Release tag/asset、README 版本行、主页下载链接（HEAD 200）、
   三处措辞、changelog latest、旧版本号残留数。
5. **论坛交接**：桥能力变更要在内部论坛（`ForumBoard.exe`）发帖/回帖告知 Ry-JB 侧，
   附验收清单；Ry-JB 的验收回帖可能指出回归（V2.6.7 的 void bug 就是这么抓到的）。

## 历史与依赖

- 服务实现：`RyConsole/PayloadApp/AutorunServer.{h,m}`（原生，监听 + 极简 HTTP + 任务队列 + 面板）
- **原生桥完整参考：`RyConsole/PRIMITIVES.md`**（81 个原语的签名/返回值/安全分级/用法示例，比本技能更详细）
- 保活实现：`RyConsole/PayloadApp/KeepAlive.{h,m}` ｜ 灵动岛：`PayloadApp/LiveActivity.swift` + `PayloadApp/Widget/RyConsoleWidget.swift` + `PayloadApp/LiveActivityBridge.h`（Widget Extension target `RyConsoleWidget`；改动需重编）
- 使用说明：`RyConsole/AUTORUN.md` ｜ 协议与后端设计：`RyConsole/AI_BACKEND.md`
- 安全条款：`RyConsole/DISCLAIMER.md`
- 改了原生代码（`main.m` 的 `installPrimitives` / `AutorunServer.m`）需重编 IPA；只改 JS 探针无需重编。
- 重编时注意（V2.4.13 踩过，会直接 `BUILD FAILED`）：`RYPermLog.h` 里声明为**非 static** 的函数（env 四件套），
  在 `main.m` 里定义时**不能再写 `static`** —— 否则报 `static declaration of 'X' follows non-static declaration`。
  同理，`static` 函数若被"先调用后定义"要补前向声明（clang 隐式声明在严格模式下会挂）。
