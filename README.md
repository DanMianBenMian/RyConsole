# RyConsole

RyConsole 研究控制台（未签名 IPA 云构建）

> 当前版本：**V2.7.2**（build 95，2026-12-13）

## 更新说明
- **V2.8.1**：新增双向文件传输：iPad→Windows `ryc_autorun.py pull`、Windows→iPad `push`，每块 256KB；桥侧加 fileAppendB64 支持分块上传。bridge_help v2.3。
- **V2.8.0**：新增结构化文件通道：fileReadB64(path,{offset,length}) 分块读回传（单次上限 512KB，防大文件崩）、fileInfo 元数据、fileCopy 沙盒内复制；CLI 可指定路径跑 PoC。bridge_help v2.2。
- **V2.7.2**：换用真源码 ceoca69/wwdxwd 重建 CoreMedia PoC 交互 GUI（与分发 IPA 一致：Target path/Run/Run Log/Clear/Export result）；导出为 .bin/.zip 二进制文件（非日志 txt），CLI 返回 run.log + 产物 base64。
- **V2.7.1**：重建 CoreMedia PoC 的交互式 GUI（与分发 IPA 一致：Target path 输入框 / Run / Run Log / Clear / Export result）——之前误用了 GitHub 极简版源码（自动跑、只有 done），现改为交互版 dylib；CLI 独立附加不变。
- **V2.7.0**：修复 PoC GUI（Auto Layout）；App 选项卡位置冲突修复；动画全改 0.6s 非线性（打开从白条飞出/最小化飞入白条/关闭向中心收紧）；菜单纵向贴近白条；iPhone 隐藏白条、扩大触发区；有前台 App 也显示白条；多任务选 RyConsole = 最小化保留后台；资源页去图标；删除最小化提示。
- **V2.6.9**：新增内嵌 CoreMedia PoC（CVE-2026-112706）；多任务切换改右侧白条（仅后台时出现）+ 居中菜单；红绿灯移至右上角（液态玻璃）；后台点击恢复不重启；App 选项卡全部/适用；CLI appList/coreMediaPoC（产物可导出）；bridge_help v2.1。
- **V2.6.8**：内嵌 MetricMeasurement（非越狱全进程 CPU/内存监控）；资源页新增 App 段 + 全屏窗/红绿灯/诊断悬浮球；CLI mmProcesses/mmOpen 等（数据命令不开 GUI）；bridge_help v2.0。
- **V2.6.7**：修复 void 返回函数（CFDictionarySetValue 等）的保活回归——opts {void:true}/{keep:false} 跳过返回值 retain；bridge_help v1.9。
- **V2.6.6**：修复 callPtr 返回值未保活导致的传参挂起（帖 #29，真因是对象生命周期而非 PAC 签名）；返回值先剥 PAC 签名再纳入存活表，bridge_help v1.8。
- **V2.6.4**：#27 通用 C 回调 trampoline（callbackAddr/State/Reset）+ #26 PAC 对象句柄（objHandle 系），解锁 CGPDF 回调式 API、绕开 hex 往返丢签名。
- **V2.6.5**：#28 回调内 PopString（callbackPopArm / callbackPop），拿 CGPDF 内容流真 TXTC 对象；bridge_help v1.7。
- **V2.6.3**：软件更新体系——启动检查更新 + 顶部液态玻璃横幅（5s 渐隐）、设置/关于「更新日志」、通用「软件更新」页、二级菜单按钮统一、Autorun 渐进式披露（含安全边界卡）。
- **V2.6.2**：官方源资源包改走 api.github.com 下载（规避 raw CDN 缓存脏读）；primHelp 全量补齐（116 条，221 原语 100% 有文档）；标准包 v1.2。
- **V2.6.1**：资源包体系完善——官方源（安装/更新/已安装三态 + 环形进度并发下载）、6 个 `pack*` 命令、安全安装（失败不损坏本地包）、纯 native zip 解压、彻底删除包、UI 重做。
- **V2.6.0**：架构重置——110+ 元原语全部 compiled in main（12 能力域）；移除 zsign/OpenSSL 与运行时 dylib 体系；脚本/桥/资源包三段并列，桥经资源包整合分发。
- **V2.5.1 / V2.5.0**：（历史）dylib 运行时原语包 + zsign 签名引擎——已在 V2.6.0 移除。

- **V2.4.36**：新增结构化 OOL mach 消息原语 `machMsgSendOol` / `machMsgRecvOol`（桥内按 xnu LP64 布局构造 `mach_msg_header_t` + `mach_msg_body_t` + `mach_msg_ool_descriptor_t`，无需手写字节）；`primHelp` 补登记 `memAlloc` / `memFree` / `machMsgSend` / `machMsgRecv` / `iokitCallEx` / `iokitCallPort` / `vmAlloc` 族 + syscall 实际用例。旧的 `machMsgSend` / `machMsgRecv` 签名保留供 A/B 回归。
- **V2.4.35**：`memAlloc` / `memFree`（vmAlloc 别名，持久可写）+ `machMsgSend` / `machMsgRecv`（超时版，`MACH_RCV_TIMEOUT`，不挂 eval）；`primHelp` 改为自动发现已注册原语。
- **V2.4.33**：修复链式 `objc_msgSend` 接收者悬垂 SIGSEGV（JSC autorelease pool）；修 Autorun UI 状态不刷新；构建 SDK 回归 iOS 26（液态玻璃控件）。
- **V2.4.32 / V2.4.31**：Fig 握手 raw XPC 对象注入；跨沙盒读（XPC 回包 FD 抽取 + `fdPread`）。
- **V2.4.30 / V2.4.29**：`callPtr` 扩到 16 参（打通 async 外部方法）；`iokitCallEx` 可控标量输出个数（根治 `outCnt` 硬编码 16）。
- **V2.4.26**：基于 V2.4.24 远程连接能力持续迭代，修复若干问题并增强沙盒逃逸 JS 探针。
- **V2.4.24**：新增「远程连接」模式 —— RyConsoleServer（PC 端 aiohttp 双 WS 中继 + 内置 cloudflared quick tunnel 隧道 + token 鉴权），并支持远程保活与灵动岛实时活动。
- 历史版本与完整变更见 Releases 页面，以及仓库内 `RyConsole/ERRATA_AND_TOOLING.md` / `RyConsole/PRIMITIVES.md`。

## 资源包（V2.6+ 核心）

「资源」Tab 三段并列：**脚本 / 桥 / 资源包**。原生能力全部编译进主程序，
JS 层的桥与脚本通过 `.rct` 资源包整合分发——改能力不用重编 IPA。

- **资源包 = `.rct` 文件（zip）**，结构 `system.json` + `bridge/*.js` + `script/*.js`。
- 内置两包：`ryc_safety`（安全兜底）、`ryc_standard`（标准 JS 桥 + engine.js）。
- 官方源：GitHub `ResourcePack/` 目录，可视化安装/更新/删除；导入本地 `.rct` 走同一套安全安装。
- 所有包（含内置）可禁用/彻底删除，桥可单独开关。
- Agent 命令：`packList()` / `packInfo(key)` / `packSet(key,on)` / `packRemove(key)` /
  `packBridge(key,bridge,on)` / `packImport(path)`。

详见 Skill `ryconsole-autorun` 的「资源系统」章节（含从零制作并发布资源包的流程）。

## 简介

iOS / iPadOS 安全研究 harness（自签侧载环境）。原生 C 底座 + JavaScriptCore JS 桥动态加载，提供原生原语（mach / IOKit / syscall / 内存读写 / ObjC runtime / XPC 等）与 JS 桥探针，用于沙盒逃逸、LPE、内核审计等研究。

在设备上直接敲 `primHelp()` 可查看全部原语的自解释手册（签名 / 参数范围 / 返回 / 错误码），`primHelp("mach")` 之类按名字过滤，`primErrors()` 看错误约定，`primMissing()` 看还没自解释的桥。

## 原语能力速查

| 分类 | 代表原语 | 用途 |
|---|---|---|
| IOKit | `iokitEnum` / `iokitOpen` / `iokitCall` / `iokitCallStruct` / `iokitCallEx` / `iokitMapTry` | 枚举服务、打开 UserClient、标量/结构化 externalMethod 调用（V3 攻击面主战场）|
| 内存 | `memRead` / `memWrite` / `vmAlloc` / `memAlloc` / `memFree` | 本进程内存读写与持久可写缓冲（地址用 `0x…` hex 串）|
| Mach | `portAlloc` / `portInsertRight` / `machMsgSend` / `machMsgRecv` / `machMsgSendOol` / `machMsgRecvOol` | 端口生命周期、裸/结构化 mach 消息收发（OOL 描述符 + 超时接收）|
| FFI | `callPtr` / `callVariadic` / `syscallN` / `syscall` / `syscallRaw` / `sysctlSock` | C 函数指针调用、变参 ABI、syscall（带号段校验 + 死亡名单）|
| ObjC | `objc_getClass` / `objc_msgSend` / `objc_msgSendSafe` / `objcDesc` | Objective-C runtime 调用（堆对象返回值存活表已处理）|
| XPC | `machScan` / `xpcConn` / `xpcSendMsg` / `xpcSendObj` / `dlsymAddr` | 服务发现、XPC 消息、符号解析 |
| 竞态 | `threadSpawn` / `threadJoin` / `raceBarrier` / `raceSlotSet` / `raceRounds` | 多线程 Mach/vm 竞态 harness |
| IOSurface | `iosurfaceCreate` / `iosurfaceLock` / `iosurfaceRead` / `iosurfaceWrite` | 后备内存观测通道 |
| 环境 | `envState` / `envNet` / `envCred` / `envReset` / `appInfo` | 凭据/网络/身份自省与重置 |

详细签名以设备上的 `primHelp("<名>")` 为准，`ERRATA_AND_TOOLING.md` 版本表有逐版修复记录。

## 安装

未签名 IPA，需自签侧载（全能签 / 牛蛙 / TrollStore 等，依设备环境）。仅用于研究场景。

## 用法速览

1. 侧载后在 App 内启动 Autorun 监听（默认 `8899`），或通过「环境」页查看可达地址。
2. PC 端用 `RyConsoleAutorun/ryc_autorun.py` 或 `tools/ryc_gui.py` 连上 iPad 提交 JS 探针。
3. 探针里先 `primHelp()` 看可用原语，再按签名调用；失败一律先看 `krWhy()` / `primErrors()`，别贴裸数字。
4. 结构化 OOL 自发自收最小例子：

```js
var p  = portAlloc(); portInsertRight(p);
var a  = memAlloc(16);
memWrite("0x" + a.toString(16), "4142434445464748");
var s  = machMsgSendOol({ port: p, ool: [{ addr: "0x" + a.toString(16), size: 8 }] });
var r  = machMsgRecvOol({ port: p, maxSize: 2048, timeoutMs: 1000 });
print(s.krName + " / " + r.krName + " / recv ool = " + (r.ool && r.ool[0] ? r.ool[0].b64 : "none"));
memFree("0x" + a.toString(16), 16);
```

## 目录

- `RyConsole/`：iOS 端源码（XcodeGen `project.yml`，云构建未签名 IPA）；`PayloadApp/main.m` 是原生桥，`RyConsoleScripts/*.js` 是可热重载的 JS 桥。
- `RyConsoleServer/`：PC 端中继服务（aiohttp 双 WS + cloudflared 隧道，CLI / tkinter GUI 双入口）。
- `RyConsoleAutorun/`：PC 端探针客户端（已并入本仓库，见下）。

## 构建

iOS 端由 GitHub Actions（`.github/workflows/console-build.yml`）在 macOS runner 上用 XcodeGen + `xcodebuild` 构建未签名 IPA；`project.yml` 的 `CFBundleShortVersionString` / `CFBundleVersion` 是版本号单一事实源。JS 桥脚本在 App 内可热重载，无需重编 IPA。

## 免责

仅供 iOS 安全研究学习，使用者须遵守当地法律与 Apple 许可协议。仅在**自己拥有或明确授权**的设备上使用。

<!-- MERGED 2026-10-30: RyConsole is now public; RyConsole-Autorun client folded in below -->
> **历史仓库** `https://github.com/DanMianBenMian/RyConsole-Autorun` 的源码与 release 已全部并入本仓库（2026-10-30），旧仓库仅作历史留存。

## RyConsoleAutorun (PC 端探针客户端, 已并入本仓库)

原 `RyConsole-Autorun` 仓库的 PC 端探针客户端已合并到本仓库 `RyConsoleAutorun/`：

- `RyConsoleAutorun/ryc_autorun.py`：连上 iPad、提交 JS 探针、轮询结果。
- `RyConsoleAutorun/probe_env.js`：示例探针。
- `RyConsoleAutorun/skill/`：给 AI Agent 用的操作指南 Skill。

用法见 `RyConsoleAutorun/README.md`。仅在你拥有 / 授权的设备上使用。
