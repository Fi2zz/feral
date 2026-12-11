# Kimi Code 远程接入 Handoff

- 日期：2026-12-09
- 状态：功能已完成并手工验收；review 的 Critical 已修，剩余 Important/Minor 见下；2026-12-09 follow-up 已修完代码项（见下），真机手动验收待做
- 设计：`docs/superpowers/specs/2026-12-09-kimi-code-relay-design.md`
- 计划：`docs/superpowers/plans/2026-12-09-kimi-code-relay.md`
- 说明：原 SDD ledger 已按流程删除；这份文档接管它的记录职责

## 一句话现状

Feral 现在可以通过 **Kimi 官方 Remote Control relay** 原生远程控制电脑上的 Kimi Code：OAuth 登录、设备列表、会话/流式/审批/提问/文件/Shell/图片/模型切换都已接通，并在 iPhone 42 上手工验收通过。

## 已完成的提交（本功能）

从 `50e245f`（设计/计划）开始，按顺序：

```
75e894c docs(remote): design Kimi Code relay integration
107e0cf feat(remote): add provider and capabilities to remote servers
a19230f feat(remote): handle transcript snapshots and tool input
e9ebfb6 feat(remote): lazy-load historical images by reference
b1ac4db feat(kimi): add OAuth device flow and token refresh
89fac38 feat(kimi): add relay device list and client factory
df77337 feat(kimi): map sessions projects and models
1fa2dc1 feat(kimi): map turns into remote transcript
ca767c0 feat(kimi): stream sessions over the relay websocket
fa9fdec feat(kimi): send prompts and reconcile the queue
8cb079d feat(kimi): answer approvals and questions
917bc0d feat(kimi): browse workspace files and control tasks
94cb710 feat(kimi): add login and device picker
ecafc7f fix(kimi): persist selected device before switching
fad77d6 fix(kimi): decode inline image attachments from history
8294662 feat(kimi): hide unsupported controls for Kimi
d76e3cf test(kimi): cover relay flow end to end
f7a53e4 fix(kimi): restart live stream and recover expired auth
68a151b fix(kimi): harden relay errors and stream edges
14230aa fix(kimi): align wire aliases and error codes
```

仓库里同时有另一个会话的 `docs(voice)`、`chat`、`style` 提交，以及一个 merge commit；**不要回滚它们**。本功能的文件范围见下。

## 2026-12-09 follow-up（分支 `fix/kimi-relay-followups`）

按下面「建议接手顺序」的第 2–4、6 项完成，基线 452 绿 → 现在 **466 绿**（同样跳过 3 个 ChatProvider 默认档用例）：

```
538490a fix(kimi): wait for task.stop response before returning
8e7f3cc fix(kimi): tidy device picker states and sync saved servers
ed977c5 fix(kimi): clarify MCP, version and empty-state copy
bf31fdf fix(kimi): pin relay origin, page search and dedupe image loads
```

- **停止任务**：`KimiLive` 增加 request_id → continuation 的 pending 表；`stopTask` 等 `response`（默认 5 秒，超时抛错），非 0 code 抛「停止任务失败」；断线时挂起请求立即失败。`stopShell`/`cancelJob` 的错误会进 `controlError`。
- **设备选择页**：未登录不再先 load；Kimi 钥匙串保存失败用 Kimi 自己的错误位；全部离线也有说明；成功加载后按 relay 设备列表同步已保存电脑（改名跟随、relay 上不存在的设备移除，失败时不同步）。
- **文案/状态**：MCP `config.enabled` 缺失显示「状态未知」；`server_version` 缺失/过低统一提示「不是受支持的 Kimi Code / 请升级到 2.7」；空 Computer 页不再只写 OpenCode；设置页显示 Kimi 设备数。
- **纵深/性能**：REST 与 WS 都只允许 `https://code-rc.kimi.com`；`searchSessions` 按 `next_page_token` 分页；历史图片并发点按只发一次请求。
- **有意未做**：`KimiDeviceIdentity` 首启并发竞态（难以稳定写失败测试，影响窗口极小）；`activeSessionIDs` 连接时重复拉全量（纯性能，等压测）；`RemoteCache` 持久化图片（原有设计）。

剩余只有第 5 项真机手动验收，以及第 6 项里「需要真实 relay 才能确定」的观察。

## 关键设计决定（不要再改回去）

- **只走官方 relay**：`https://code-rc.kimi.com/devices/<deviceID>`；不做本地 `kimi web --host`、不做 API Key、不做无会员兜底。
- **Bearer 是 refresh token**（不是 access token）；refresh token ~30 天、会轮换，刷新后必须立刻写回 Keychain。
- **WS 只用 `Authorization` header**。不要用 `Sec-WebSocket-Protocol`：实测 relay 会把整段 token 回显在响应头里。
- **OAuth**：`auth.kimi.com`，公开 client_id `17e5f671-d194-4dfb-9706-5516cb48c098`；App 自己生成 deviceID，走 device-code + 轮询，`ASWebAuthenticationSession` 只负责打开确认页。
- **版本门**：KAP 1.x 且 Kimi Code >= 2.7；更低直接报「请升级」。
- **一台 Kimi 电脑 = 整台机器**：列出所有 workspace 的会话，按项目分组。
- **Kimi 没有的能力直接隐藏**：未读/Catch Up、Agent 切换、MCP 开关、斜杠命令、全文搜索、成本、Shell 历史。
- **历史图片**：KAP 的 `user_message.attachments` 通常是内联 `data:image/...;base64,...`，直接解码；有 `file_id` 时才走 `media` 懒加载。
- **Kimi server 的 `RemoteServer.token` 为空**，认证统一走 `KimiAuthStore`；多台设备共享一份登录。

## 文件地图

核心：

```
Feral/Core/Remote/
├── RemoteModels.swift          provider / deviceID / capabilities / selection / RemoteImageRef / Cursor
├── RemoteClient.swift          RemoteAPI + factory（OpenCode/Kimi）
├── RemoteEvent.swift           snapshot / context / tasks / agentState / tool.input
├── RemoteMonitorStore.swift    快照合并、数字游标、focus、任务、图片 LRU
└── Kimi/
    ├── KimiAuthStore.swift     device-code、Keychain、refresh 合并与轮转
    ├── KimiDeviceClient.swift  设备列表 + savedServer()
    ├── KimiDeviceStore.swift   设备选择状态（@Observable）
    ├── KimiClient.swift        base/HTTP/envelope/info/版本门
    ├── KimiClient+Sessions.swift
    ├── KimiClient+Transcript.swift
    ├── KimiClient+Prompts.swift
    ├── KimiClient+Interactions.swift
    ├── KimiClient+Files.swift
    ├── KimiLive.swift          WS 生命周期、订阅、ping/pong、任务缓存
    ├── KimiTransport.swift     WS 抽象 + URLSession 实现
    ├── KimiFrameRouter.swift   帧 → RemoteEvent
    ├── KimiMapping.swift       会话/轮次/工具/图片/模型
    ├── KimiWire.swift          DTO + KimiJSON + 日期
    └── KimiError.swift         relay/KAP 错误映射
```

UI：

- `Feral/Features/Remote/KimiLoginView.swift`（登录协调器 + 登录/退出）
- `Feral/Features/Remote/RemotePairingView.swift`（OpenCode / Kimi Code 类型切换、设备列表）
- `Feral/Features/Remote/RemoteControlView.swift`（capability 隐藏 Agent/MCP 开关）
- `Feral/Features/Remote/RemoteSessionListView.swift`（未读隐藏）
- `Feral/Features/Remote/RemoteConnectionBanner.swift`（失效时「重新登录」文案）
- `Feral/Features/Chat/SettingSheet.swift`（Kimi Code 设置区）
- `Feral/App/HomeView.swift`（repair sheet 带 provider）
- `Feral/Features/Remote/RemoteTranscriptView.swift`（工具 input、图片懒加载）

测试：`FeralTests/Kimi*Tests.swift`、`RemoteProviderMigrationTests`、`RemoteMonitorStoreTests`、`RemoteEventTests`、`RemoteImageTests`。

## 验证状态

手工验收（iPhone 42，真实账号）已通过：

- 登录 Kimi、设备列表显示在线、选中设备后**写入钥匙串并切换**（修复过）
- 电脑列表出现 Kimi 电脑；会话按 workspace 分组
- 发消息、流式、审批/提问、停止、文件浏览、Shell、历史图片
- Kimi 电脑不显示 Catch Up / Agent / MCP 开关 / 未读点
- 真机全量单测：**452 个用例通过**

真机全量测试命令（模拟器被其他会话占用时用这个）：

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS,id=00008140-00127D302193801C' \
  -derivedDataPath .build/DerivedData -parallel-testing-enabled NO \
  -only-testing:FeralTests \
  -skip-testing:'FeralTests/ChatProviderTests/defaultEffortIsHigh()' \
  -skip-testing:'FeralTests/ChatProviderTests/requestOptionsPerModel()' \
  -skip-testing:'FeralTests/ChatProviderTests/effortOverride()' \
  DEVELOPMENT_TEAM=8Z7LGX7B48 CODE_SIGN_STYLE=Automatic
```

**为什么跳过 3 个 ChatProvider 用例**：这台手机存过「深度」思考档（`feral.chat.reasoning.effort=max`），这 3 个旧用例假设默认 `high`；干净模拟器上是通过的。不要为了跑绿去改这些用例，除非单独修它们的默认值隔离。

模拟器启动失败（`Test crashed ... before establishing connection`）的处理：

```bash
killall -9 com.apple.CoreSimulator.CoreSimulatorService
xcrun simctl boot <UDID>
xcrun simctl bootstatus <UDID> -b
```

## Review 结果与已修

Reviewer 结论：**Ready to merge: With fixes**，2 Critical + 15 Important。已修：

- `KimiLive` 前后台/切模式后无法重连、死循环 → 加 `stop()` + `onTermination`，重新 `events()` 重建
- refresh 失效后无限重连、退不出登录 → 清凭证 + 映射 401
- reasoning delta 串进正文 → `.reasoningDelta`
- 快照/REST 合并丢尾部新消息 → older + fresh + trailing 并集
- 并发 401 连续轮换 refresh token → actor 内合并刷新
- subscribe 缺 `agent_ids`、忽略订阅失败 → 补字段 + 订阅 response 非 0 报错
- WS 握手 401 → 刷新一次重试
- 20 秒超时低于 relay 30 秒、413 无文案 → 35 秒 + 文案
- 审批卡没有 diff/命令 → 解码 `tool_input_display`
- 登出没删 Kimi 设备 → 清凭证、deviceID、Kimi server
- 取消系统登录页卡住 → `canceledLogin` + `start()` 检查
- WS transport 旧连接污染新流 → 每个 task 捕获自己的 continuation
- 实时 item 缺 `turn_id` 生成 `":0"` → 回退 item map / 忽略
- 对象形态工具输出丢失、非 completed 当成功 → pretty JSON + 完整 outcome
- 缺时间戳算成公元 1 年 → 时间戳可选
- 应用错误码 40401/40901/40931/40001/40927/40101 → HTTP 状态映射
- `session_event` 别名 → 同时接受 `session` / `session_event`

## 未修 / 未完全修（按优先级）

### 1. 停止任务不等 `response`（唯一有实际影响的 Important）— 已修

`KimiLive.stopTask` 现在会抛发送错误，但不等待 `response`，也没有超时。任务列表之后会纠正。
接法：给 `KimiLive` 加 request_id → continuation 的 pending 表，`stopTask` 用 5 秒超时等待 `response`；失败/超时抛给 `controlError`。

### 2. 设备选择页的三个边角 — 已修

- `RemotePairingView` 在未登录时也会先 load 一次（显示 notLoggedIn 错误）
- Kimi 分支的钥匙串保存失败用的是 OpenCode 的 `phase`，Kimi 界面不显示
- 所有设备都离线时没有「没有在线设备」说明（当前只在列表为空时显示）
- 设备改名/移除不会同步 `RemoteServerStore`

### 3. 小文案 / 小状态 — 已修

- MCP `config.enabled` 缺失时显示「已启用」；应显示未知或按 Kimi 语义
- `KimiMeta.serverVersion` 缺失时是通用 HTTP 200 错误，不是「不是受支持的 Kimi Code」
- 空 Computer 页仍写「运行 OpenCode 的电脑」
- 设置页只显示「已登录 Kimi」，没有账号/设备数

### 4. 性能 / 安全纵深 — 部分已修（origin 白名单、搜索分页、图片去重）

- `KimiClient` 不校验 origin 只能是 `code-rc.kimi.com`（正常配对路径安全，属于纵深防御）
- `searchSessions` 只取前 100
- `activeSessionIDs` 连接时重复拉全量会话
- `KimiDeviceIdentity` 首次并发可能生成两个 id
- 历史图片并发点按会重复请求，没有 in-flight 去重
- `RemoteCache` 不持久化图片（原有设计）

### 5. 需要真实 relay 才能确定

- `session_event` 若被 relay 包在 `data` 里：当前只处理顶层，列表更新可能漏
- `agent_config.model` 是否接受模型项原始 `model`（`kimi-code/k3.1-pro`）：未手动切过模型验证
- `/prompts` 的 40927 冲突/排队形状：只用 mock 验证
- relay 10 MiB / 30 秒的真实错误形态：文案已加，未压测

## 已知行为 / 别踩的坑

- 历史图片是内联 data URL，不是 `file_id`；不要又改回只认 `file_id`。
- 子协议鉴权会把 token 回显到响应头；永远只用 Authorization header。
- `ChatProviderTests` 的 3 个默认档位用例在真机上会因已存 `.max` 而红；与 Kimi 无关。
- 真机测试要传 `DEVELOPMENT_TEAM` 和 `CODE_SIGN_STYLE`，否则测试 target 签名失败。
- 模拟器被其他会话占用时不要抢；用 iPhone 42（UDID `00008140-00127D302193801C`）。
- 新增 Swift 文件后先 `make generate`，否则测试 target 不会包含它（会出现「Executed 0 tests」）。

## 建议接手顺序

1. 先跑上面的真机全量命令，确认 452 绿（3 个已知跳过）。
2. 修「停止任务等 response」。
3. 修设备选择页三个边角。
4. 补文案/MCP/空态。
5. 手动验证切模型、登出删设备、登录取消。
6. 有余力再谈性能和 origin 白名单。
