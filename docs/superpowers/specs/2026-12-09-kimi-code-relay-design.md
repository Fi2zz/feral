# Kimi Code 远程接入设计（官方 Remote Control）

- 日期：2026-12-09
- 状态：已实现（2026-12-09）
- 范围：Feral 现有 Remote（Computer）能力接入 Kimi Code 官方 Remote Control
- 实施计划：`docs/superpowers/plans/2026-12-09-kimi-code-relay.md`
- 依据：本机 KAP 1.0.0 / server 2.9.x 实测；`qkunio/mooncode`、`mengxiyou/KimiRC` 的 relay 实测记录；`MoonshotAI/kimi-code` 源码

## 意图

用户是 Kimi 付费会员，Kimi Code CLI 用 OAuth（managed `kimi-code`）登录。目标是人不在电脑旁时，用 Feral 现有的远程界面继续驱动电脑上的 Kimi Code：看进度、发任务、审批、提问、停止、看文件。

只接**官方 Remote Control 链路**：

```
Feral ──HTTPS/WSS──► code-rc.kimi.com（Kimi relay）──► 电脑上的 kimi rc / 桌面版内置 server
```

不接本地 `kimi web` 直连，不做 API Key，不做无会员兜底，不嵌官方 Web UI。手机端只持有自己的 Kimi OAuth 凭证；本地 server token 由 relay 隧道注入，手机永远接触不到。

## 目标

- 现有 RemoteSession 相关功能全部可用：会话增删改/归档/分支/导出、流式正文与思考、工具调用与 diff、审批与提问、排队/插话/停止、图片附件、模型切换、上下文用量、文件浏览与预览、Shell 与后台任务、MCP 列表、连接诊断。
- 复用现有 `RemoteMonitorStore` 和全部 Remote 视图；不为 Kimi 另写一套聊天界面。
- 登录一次后列出账号下的在线设备，点选即连；蜂窝网络可用，不需要同一局域网。
- Kimi 没有的能力不模拟、不造数据：隐藏入口，接口层明确报不支持。

## 非目标

- 不做本地 `kimi web` / `--host` / `server.token` 的直连方式。
- 不做 API Key、无会员、自建 relay。
- 不在 App 内嵌官方 Web UI / WebView。
- 不接 `kimi rc` 的网页地址做配对；v1 不做扫码/粘贴链接（2026-12-21 已新增扫码连接，见 `2026-12-21-kimi-code-qr-pairing-design.md`）。
- 不做通知 / APNs、Share extension、语音通话、Live Activity。
- 不做子代理独立轨迹（OpenCode 侧也还没做）。
- 不做 Kimi 没有的东西：未读/已读回执与 Catch Up、Agent/profile 切换、MCP 启停、斜杠命令、跨会话全文搜索、成本、Shell 任务历史。

## 约束

- **会员与账号**：relay 要求付费会员、手机与电脑同一 Kimi 账号；本机实测 `max_devices = 8`（不是文档里常说的 3）。只支持登录一个 Kimi 账号。不做非会员路径。
- **电脑必须在线**：电脑上要开着 Remote Control（`kimi rc` 或 Kimi Code Desktop 的「远程控制」），保持唤醒联网；一台机器同时只能一个 RC 实例。
- **relay 是闭源服务**：`code-rc.kimi.com` 的隧道实现不公开，第三方使用不是正式承诺；协议可能变。保留版本门与兼容层，失败时给可读提示，不静默降级。
- **Bearer 是 refresh token**：relay 认 `Authorization: Bearer <refresh_token>`，不认 access token。refresh token 约 30 天、会轮换、绑定签发时的 device_id。手机必须自己跑 device-code flow，不能复用电脑上的 token。
- **HTTP 隧道限制**：单请求约 10 MiB / 30 秒。导出 ZIP、大文件预览可能超限，必须原样报错，不截断。
- **ATS**：全部 HTTPS/WSS，不需要 `NSExceptionDomains`，也不改 `Info.plist`。
- **服务端版本**：只支持 KAP 1.0 / Kimi Code 2.7+（turns/items + interactions）。更老的电脑给「请升级 Kimi Code」提示，不做 2.0–2.6 的回退。
- 部署目标 iOS 26，沿用 Swift 5 语言模式与 `RemoteAPI` 测试替身。

## 方案选择

### 候选

| 方案 | 做法 | 取舍 |
|---|---|---|
| A. relay-only | OAuth 登录 → 设备列表 → relay 上的 KAP；删除本地直连 | 用户目标最贴；HTTPS 到处可用；多一个 OAuth 模块，依赖闭源 relay |
| B. relay + 本地双通道 | 同时支持设备列表与地址+token | 多一套配对/网络/ATS 方案，维护面翻倍；用户明确不要 |
| C. 本地直连 only | `kimi web --host` + Tailscale | 需要隧道与明文 HTTP 处理；出门场景更麻烦；用户明确不要 |

### 结论

选 A。认证、端点、设备发现都是新增，但 KAP 的 REST/WS 映射与现有 Remote 视图可以整段复用；本地直连相关的 Tailscale / ATS / `--allowed-host` / token 轮换全部从设计里删除。

## 总体结构

```
KimiAuthStore（OAuth + Keychain）
        │ refresh token
        ▼
RemoteServer(provider: .kimiCode, url: https://code-rc.kimi.com, deviceID: …)
        │
        ├─ KimiClient      REST：{url}/devices/{id}/api/v1/**
        ├─ KimiLive        WS：wss://…/devices/{id}/api/v1/ws?client_id=…
        ▼
RemoteMonitorStore（provider 无关）
        ├─ sessions / messages / pending / tasks
        ├─ capabilities
        └─ handle(RemoteEvent)
                │
        Remote 视图
```

### 文件落点

```
Feral/Core/Remote/
├── RemoteModels.swift            + provider、deviceID、capabilities、selection、RemoteImageRef、RemoteServerInfo(product/KAP 版本)
├── RemoteClient.swift            + factory、协议新钩子与默认实现
├── RemoteEvent.swift             + 快照/任务/上下文、tool.input
├── RemoteMonitorStore.swift      + 聚焦、任务、capability 分支
└── Kimi/
    ├── KimiAuthStore.swift       device-code flow、凭证与刷新、登出
    ├── KimiDeviceClient.swift    /v1/remote/devices 列表
    ├── KimiClient.swift          KAP REST → RemoteAPI
    ├── KimiLive.swift            WS 连接、订阅、心跳、请求/响应、任务缓存
    ├── KimiTransport.swift       WS 传输抽象（URLSession 实现 + 测试替身）
    ├── KimiMapping.swift         KAP DTO → Remote* DTO
    └── KimiError.swift           KAP code / relay 错误 → RemoteError
```

## 认证与设备

### OAuth 设备码

与 `kimi login` 同一套公开客户端，常量：

```swift
oauthHost  = "https://auth.kimi.com"
relayHost  = "https://code-rc.kimi.com"
clientID   = "17e5f671-d194-4dfb-9706-5516cb48c098"
```

流程：

1. 生成并持久化 App 自己的 `deviceID`（UUID），后续所有 auth 请求带 `X-Msh-Device-Id`；再带 `X-Msh-Platform/Version/Device-Name/Device-Model/Os-Version`。
2. `POST /api/oauth/device_authorization`，表单 `client_id` → `device_code / user_code / verification_uri_complete / interval / expires_in`。
3. `ASWebAuthenticationSession` 打开 `verification_uri_complete`（链接自带 user code，用户只需确认）；callback scheme 永远不会触发，token 靠轮询拿。
4. 按 `interval` 轮询 `POST /api/oauth/token`：`client_id + device_code + grant_type=urn:ietf:params:oauth:grant-type:device_code`。处理 `authorization_pending / slow_down / access_denied / expired_token`。
5. 成功后存 `refresh_token / access_token / expires_in / token_type` 到 Keychain；日志不打印 token。

### 凭证生命周期

- relay 只用 `refresh_token`；`access_token` 只用来判断何时刷新。
- access token 到期前后台调 `POST /api/oauth/token`（`grant_type=refresh_token`），**服务端可能轮换 refresh token，必须立刻写回 Keychain**，否则下次把自己登出。
- `KimiAuthStore` 是 actor，刷新串行化；所有请求先取有效 token，避免并发刷新互相覆盖。
- 任何 relay 请求 401：先强制刷新一次再重试；仍失败 → 清除登录态，UI 显示「Kimi 登录已失效，请重新登录」，不删会话数据。
- 登出：清 Keychain 凭证与 deviceID 绑定，移除所有 Kimi 设备（需确认）；电脑上的任务不受影响。
- App 卸载重装 = 新 deviceID，必须重新登录。

### 设备列表

- `GET {relay}/v1/remote/devices`，Bearer refresh token → `{ devices: [{device_id, alias, status, platform, client_version, local_base_url, …}], max_devices }`。
- `status` 只有 `online` / `offline`（本机实测与上游类型一致）；只有 `online` 可选，未知值按离线处理。列表阶段不逐台探 `meta`，进设备时再校验。
- 在线/离线分组；离线置灰不可选；显示设备别名（通常是主机名）。
- 打开添加页时拉一次，之后按现有连接策略在可见时刷新；不做常驻轮询。
- 选中的设备生成 `RemoteServer(provider: .kimiCode, name: alias, url: relayHost, deviceID: id, token: "")`。
- 设备被移除/改名：下次刷新列表时同步本地条目；连不上时提示「设备离线或已关闭远程控制」。

### 服务端版本门

`GET {base}/api/v1/meta`：

- `product` 必须是 `kimi-code-cli` 或 `kimi-code-desktop`；
- `kimi_agent_protocol_version` 主版本必须为 1；
- `server_version` 低于 2.7 → 「电脑上的 Kimi Code 太旧，请升级到 2.7 或更高」；
- 缺失字段 → 「这台设备不是受支持的 Kimi Code」。
- 诊断页展示 `server_version` / KAP 版本 / relay 主机。

## 数据模型

### provider 与 server

```swift
enum RemoteProvider: String, Codable, Sendable {
    case opencode
    case kimiCode = "kimi-code"
}

struct RemoteServer {
    var provider: RemoteProvider = .opencode
    /// Kimi relay 上的设备 id；Kimi 必填，OpenCode 为 nil。
    var deviceID: String? = nil
    // url 对 Kimi 是 relay origin（https://code-rc.kimi.com），不带 /devices 路径
}
```

- 钥匙串里旧 JSON 没有 `provider` / `deviceID`，自定义 `init(from:)` 默认 `.opencode` / `nil`，不能清空已配对电脑。
- `url` 只存 origin，满足现有 `normalizedOrigin` 的“无路径”约束；Kimi 的完整 base 在客户端拼。
- Kimi 的 `token` 恒为空；认证走 `KimiAuthStore`，多台设备共享同一份登录。
- `id` 用 `"kimi-\(deviceID)"`，保证同一设备重复添加时能 upsert；设备改名只更新名称。
- `displayName` 优先设备别名。
- `RemoteServerInfo.identifies`：provider 为 `.kimiCode` 时直接为真（deviceID 已唯一确定设备），不依赖 `urls`。

### capabilities

只放影响 UI 是否渲染的差异：

```swift
struct RemoteCapabilities: Equatable, Sendable {
    var readReceipts: Bool      // 未读、Catch Up
    var agentSwitching: Bool    // 控制面的 Agent 区块
    var mcpToggle: Bool         // MCP 开关（列表仍展示）
    var globalTextSearch: Bool  // 会话全文搜索

    static let openCode = Self(readReceipts: true, agentSwitching: true,
                               mcpToggle: true, globalTextSearch: true)
    static let kimiCode = Self(readReceipts: false, agentSwitching: false,
                               mcpToggle: false, globalTextSearch: false)
}
```

由客户端静态给出。视图按它隐藏区块；后端对应方法抛 `RemoteError("Kimi Code 不支持…")`，不返回空数组假装成功。

## Kimi 接入层

### 端点

```swift
baseURL = URL(string: "https://code-rc.kimi.com/devices/\(deviceID)")!
REST    = baseURL + "/api/v1/…"
WS      = wss://code-rc.kimi.com/devices/\(deviceID)/api/v1/ws?client_id=\(liveClientID)
```

- REST：`Authorization: Bearer <refresh_token>`。
- WS：同样用 `Authorization` header（`URLSessionWebSocketTask` 配 `URLRequest`）。**不用子协议**：实测 relay 会在 `Sec-WebSocket-Protocol` 响应头里原样回显整段 token，等于把凭证写进网络元数据。已实测：header 握手 `101`，无凭证 `401`，`X-Msh-*` 不需要带。
- `liveClientID`（WS 的 `client_id`）用持久化的 App UUID（可与 OAuth deviceID 相同），重连保持一致；与 OAuth 的 `clientID` 常量无关。

### REST 映射

| `RemoteAPI` | Kimi KAP | 说明 |
|---|---|---|
| `info` | `GET /api/v1/meta` | 版本门与产品校验 |
| `redeemPairing` | — | 抛「Kimi 走设备列表」 |
| `sessions` | `GET /api/v1/sessions?archived=false&sort=updated_at_desc&page_size=100` | 按 `page_token` 翻完 |
| `archivedSessions` | 同上 `archived=true` | |
| `searchSessions` | `GET /api/v1/sessions?query=` | 标题 / 最后一句；全文搜索不做 |
| `projects` | `GET /api/v1/workspaces` | `id / root / name`；机器级，返回所有 workspace |
| `createSession(directory)` | `POST /api/v1/sessions` | 按 root 匹配 workspace 传 `workspace_id`，没有才传 `workspace_root` |
| `renameSession` | `POST /api/v1/sessions/{id}/profile` `{title}` | |
| `deleteSession` | `POST /api/v1/sessions/{id}:delete` | |
| `setArchived` | `POST ...:archive` / `:restore` | |
| `forkSession` | `POST ...:fork` | 返回新会话 |
| `exportSession` | `POST .../export` `{web_log:"",desktop:false}` | ZIP；受 10 MiB 限制，超限原样报错 |
| `commands` | — | 返回 `[]`；斜杠菜单自动隐藏 |
| `models` | `GET /api/v1/models` | `providerID=provider`，`modelID=model`，`name=display_name`，`contextLimit=max_context_size` |
| `agents` | — | 返回 `[]`；`agentSwitching=false` 时区块不渲染 |
| `switchModel` | `POST .../profile` `{agent_config:{model}}` | 用模型项里的 `model` 原值；联调确认前缀 |
| `switchAgent` | — | 抛不支持 |
| `mcpServers` | `GET /api/v1/mcp/servers` | `{name, config, mutable, origin}`；`status` 由 `config.enabled` 映射 |
| `setMCPConnected` | — | 抛不支持；v1 只读 |
| `listDirectory` | `POST /api/v1/workspace/fs:list` `{workspace, path, depth:1}` | 协议增加 `directory` 参数；先拿 `directory` 试，失败再回退所属 root（见「文件浏览的上下文」） |
| `readFile` | `GET /api/v1/fs:content?path=<绝对路径>` | 请求前用标准化 `directory` 前缀校验 |
| `runningShells` | WS `task.list` 缓存 | `kind == "shell" && status == "running"` |
| `shellOutput` | WS `task.output` 缓冲 | 只保留本次连接内的增量 |
| `stopShell` | WS `task.stop` | 等 `response` 确认 |
| `runningJobs` | WS `task.list` 缓存 | `kind != "shell"` |
| `cancelJob` | WS `task.stop` | |
| `session(id)` | `GET /api/v1/sessions/{id}` | |
| `activeSessionIDs` | 会话列表过滤 `activity == "turn"` | 也可由 `session_event` 维护 |
| `messagesPage(cursor)` | `GET .../agents/main/turns?page_size=N&before_ordinal=` | `cursor` 是最旧一轮 ordinal；`nextCursor` 取 `has_more` |
| `inbox` | `GET .../prompts` | 只取 `status == "queued"` |
| `cancelInbox` | `POST .../prompts/{prompt_id}:abort` | |
| `prompt` | `POST .../prompts` / `.../steer` | `prompt_id = messageID`；`delivery == .steer` 走 steer |
| `interrupt` | `POST ...:cancel` | 只停前台轮次，不连带后台任务 |
| `markViewed` | — | 空实现；`readReceipts=false` |
| `pendingRequests` | `GET .../interactions` | 协议增加 `sessionID` 参数 |
| `replyPermission` | `POST .../interactions/{id}` | `once→approved`，`always→approved + scope:"session"`，`reject→rejected` |
| `replyForm` | 同上 `{kind:"question", answers}` | 见下 |
| `cancelForm` | 同上 `{kind:"question", dismissed:true}` | |
| `events` | WS | 见下 |

### 文件浏览的上下文

`RemoteFilesView` 有两个入口：会话页（`session.directory`）和项目头部（项目目录）。Kimi 的 list 需要 workspace，read 需要绝对路径，规则如下：

1. `listDirectory(server:directory:path:)` 先把 `directory` 本身当 workspace 试一次（会话在 worktree / 子目录时优先列当前目录，避免列成主 checkout）。
2. 若服务端拒绝（400/404），再从缓存的 `GET /workspaces` 里找 `directory` 的最长前缀 root，用该 root + 相对路径重试。
3. 两者都失败 → 抛「这个目录不在任何 Kimi workspace 内」，不静默换成别的目录。
4. 返回的 `RemoteFileListing.directory` 用实际生效的 root；文件浏览器后续的 `readFile` 以它为基准做前缀校验，天然和列表一致。
5. `readFile(server:directory:path:)`：标准化 `path`，要求等于 `directory` 或以 `directory/` 开头，否则抛「超出项目目录」；通过后走 `fs:content`。
6. 不改 `RemoteFilesView` 的导航模型；不新增会话参数。

### 会话与轮次映射

- `RemoteSession`：`id=id`，`projectID=workspace_id`，`title`，`directory=environment_cwd ?? workspace_root`，`updatedAt=updated_at`；`model` 由订阅后的 `agent` 帧补；`idle/viewed/cost/parentID` 为 nil。
- 一轮按 `ordinal` 排序，`items` 先按 `step_index` 分组，**一个 step = 一条 assistant 消息**：
  - `reasoning` 进该 step 的 `reasoning`；
  - `tool_call` 进 `tools`（`item_id` 为工具 id）；
  - `assistant_message` 文本进 `text`；
  - `user_message` 单独一条 `.user`，附件按 `attachments` 映射，图片只生成 ref（见「附件与图片」）；
  - `notification` / `system` 映射 `.system`（compaction 也归到这里）。
- 工具卡片：
  - `status` 由 `status` + `outcome` 决定；
  - `input` 优先 `display` 的可读形式（`command` / `file_io` / `search` / `url_fetch` / `agent_call`…），否则格式化 `input`；
  - `output` 取 `output`（可能是字符串或对象，按任意 JSON 解码）；
  - `diff`：`display.kind == "file_io"` 且有 `before/after` 时生成 unified diff；`display.kind == "diff"` 直接用；
  - `files`：`display.path`。
- 工具输入要显示：`RemoteTranscriptView` 展开区在 output 上方加 `input`（等宽、可选中）；OpenCode 一直是 nil，视觉不变。
- **稳定 id**：`user_message → item_id`；一个 step 的 assistant → `"<turn_id>:<step_index>"`；工具 → `item_id`。实时帧只带 `item_id`，`KimiLive` 维护 `item_id → (turn_id, step_index)`，把 `item.delta` 贴到对应 assistant 消息。

### 实时通道

- 连接 `wss://…/devices/<id>/api/v1/ws?client_id=<uuid>`，Authorization header。
- 2.6+ 没有 `server_hello`：连上直接发 `subscribe{request_id, session_id, agent_ids}`，服务端回 `response{code}`，随后推 `turns` 快照（含 `has_more`）、`task.list`、`agent`、`context`、`goal`、`todo`。
- **心跳**：服务端约每 10 秒发 `{"type":"ping"}`，客户端必须回 `{"type":"pong"}`；带 `payload.nonce` 时原样回传。漏回会被断开。
- 增量：`item.delta`（`field=text|input_text|output`）、`item.started/updated/ended/removed`、`turn.started/updated/ended`、`turns.removed`、`interaction`、`task`、`task.output`。
- `session_event` 是全局广播，维护会话列表与 `activity`，不需要订阅。
- 重连：先重新 `subscribe` 当前会话，用 `turns` 快照覆盖尾部；不做 seq/epoch 游标续传（2.6+ 已移除，按快照收敛）。
- `focusSession(_:)`：切换会话时发 `unsubscribe` + `subscribe`；OpenCode 用默认空实现。

**已通过 relay 实测**（`kimi rc --no-open` + 真实账号）：握手 `101`；`subscribe` → `response{code:0}`；随后收到 `task.list`、`agent`（`model/thinking/permission_mode`）、`context`、`goal`、`todo`、`turns`；10.4 秒收到 `ping`，回 `pong` 后连接保持；关闭 `1000`。

### 阅读路径与合并契约

`loadDetail` 和 WS 快照都会给同一段会话，必须定死谁覆盖谁：

1. 打开会话时**照旧调用 `messagesPage`**：它是历史游标（`earlierMessagesCursor`）的来源，也是“加载更早”的基准。
2. WS `turns` 快照到达时走现有 `mergeDetail` 语义：**快照对重叠 id 是权威**；本地已有的更早消息（不在快照里）保留在前面；不因为快照只含最近 N 轮就丢掉更早的历史。
3. 快照先于 REST 到达：先落快照，REST 返回后再按同一规则合并；有交集时两边都不删对方独有的更早条目。保留 `mergeDetail` 现有的无交集分支：本地与快照完全无交集（长会话 + 浅快照 + 本地只有旧缓存）时以服务端为准，丢弃本地旧缓存。
4. 游标只向后移，规则按层分工：
   - Kimi 的 `messagesPage.nextCursor` 取该页最旧一轮的 ordinal（数字字符串）；游标比较只对 Kimi 的数字 ordinal 定义，OpenCode 的不透明游标维持现有覆盖行为。
   - 快照只消费 `has_more`：`false` 时清空游标，不再请求更早；快照本身不推进也不回退游标。
   - `loadDetail` 目前无条件用 REST `nextCursor` 覆盖 `earlierMessagesCursor`；Kimi 要改成 `min(当前游标, 本页最旧 ordinal)`（当前为 nil 时取本页值），防止快照/缓存已加载更早历史后游标被重置回更近的位置。这是 store 的 provider 分支，不影响 OpenCode。
5. 稳定 id 让合并可重复：同一轮/同一 step 在 REST 与快照里 id 相同，重复合并不产生重复消息。
6. 一轮进行中的增量只追加到 `sessionID == selectedSessionID`；切走后的增量丢弃，回来靠快照 + REST 收敛。

### 排队消息

KAP 的 WS 没有 prompt 队列帧，队列只能从 REST 读：

- 发送后看 `POST /prompts` 返回：`status == "queued"` 合成 `.inboxEnqueued`（id = `prompt_id`）；`running` 不显示。
- 收到带 `prompt_ids` 的 `user_message` item 时，对每个 id 发 `.inboxDelivered`。
- `turn.ended`、`session_event` 更新、重连后拉 `GET /prompts` 对账，只保留 `status == "queued"`（与 inbox 口径一致，active 项忽略）。
- `cancelInbox` 走 `prompts/{prompt_id}:abort`；不轮询。
- `prompt_id` 由客户端生成（schema 只要求非空字符串），现有 `msg_<uuid>` 合法；响应回 `prompt_id / user_message_id / status`，冲突返回 `40927`。以响应里的 `prompt_id` 作为关联键，不假设服务端改写。

### 事件映射

```swift
case snapshot(sessionID: String, messages: [RemoteMessage], hasMore: Bool)
case contextUsage(RemoteContextUsage)
case tasks(sessionID: String, shells: [RemoteShell], jobs: [RemoteJob])
```

| Kimi | RemoteEvent |
|---|---|
| `turn.started` | `.executionStarted` |
| `turn.ended` | `.executionEnded` |
| `item.delta` `field=text` | `.textDelta` |
| `item.delta` `field=output` | 工具输出更新 |
| `item.started/ended` | `.tool`（含 input） |
| `interaction` approval | `.permissionAsked` |
| `interaction` question | `.formCreated` |
| `session_event` | `.sessionCreated / Renamed / Moved / Archived / Unarchived / Deleted` |
| `POST /prompts` queued / `user_message.prompt_ids` | `.inboxEnqueued / .inboxDelivered` |

store 只在 `sessionID == selectedSessionID` 时把正文/工具增量写进 `messages`；会话列表类事件始终处理。

### 审批与提问

- 审批卡：`action` 用 `request.action`，`resources` 放 `tool_name` 与 `tool_input_display` 的关键字段；`tool_input_display` 是 diff 时挂到 `diff`。
- 提问卡：一道题 = 一个 `RemoteFormField`（`key=question.id`，`title=header ?? question`，`options=options[]`，`multiselect=multi_select`，`custom=allow_other`）。
- `RemoteFormValue` 增加：

  ```swift
  case selection(optionIDs: [String], other: String?)
  ```

  - 单选 + `allow_other`：选项 + 「其他」文本框，二者互斥；
  - 多选 + `allow_other`：复选 + 文本框，可同时存在；
  - OpenCode 不产出这个 case，`replyForm` 遇到时降级成 `.string` / `.strings`。
  - Codable：`.selection` 仅运行时使用，解码不产出它、不参与持久化；编码与 OpenCode 降级共用同一规则——单选写 option id 或 other 文本（`.string`），多选写 optionIDs（`.strings`，有 other 时追加文本）。
- 回填：
  - `.selection([id], nil)` → `{kind:"single", option_id}`
  - `.selection(ids, nil)` → `{kind:"multi", option_ids}`
  - `.selection([], text)` → `{kind:"other", text}`
  - `.selection(ids, text)` → `{kind:"multi_with_other", option_ids, other_text}`
  - 空 → `{kind:"skipped"}`；整卡关闭 → `dismissed: true`

### 附件与图片

- 发图：`content` 里 `{type:"image", source:{kind:"base64", media_type, data}}`，复用 `RemoteImage.data`；Feral 已压到 2048px / JPEG 0.8，远低于 10 MiB。
- 历史图片**懒加载**：`user_message.attachments` 只有 `file_id/url`，现有 `RemoteMessage.images` 是同步 `Data`，不能整页预取（会撞 relay 10 MiB / 30 秒，还会卡住翻页）。做法：
  - `RemoteImage` 增加可选的 `remote: RemoteImageRef?`（`sessionID/fileID/mime/name`），`data` 变为可选；
  - 映射分页时只生成 ref，占位显示「图片」chip；
  - 点一下才 `GET /sessions/{id}/media/{file_id}`，成功后写回该消息并在内存 LRU 缓存（上限约 32 MB）；
  - 失败保留 chip 并给可读错误，不自动重试风暴；
  - 发送中的本地图片仍然直接有 `Data`，路径不变；
  - 影响面：`RemoteImage` 随 `RemoteOutboxItem.images` 持久化在 outbox.json，`data` 改可选后旧 JSON 照常解码；`RemoteClient.prompt` 的 base64 编码与所有 `UIImage(data:)` 渲染点要处理可选（解包或占位），OpenCode 发送与渲染路径 data 恒有值、行为不变。
- 远程输入框当前只开放图片，保持现状。

### 错误

`KimiError`：

- HTTP 401 / `40101`：刷新一次 token 后重试；仍失败 → 401，store 进 `unauthorized`，提示重新登录。
- 403 / 会员相关：原样展示「需要 Kimi 付费会员」。
- 设备离线：relay 对 `GET /devices/<id>/api/v1/meta` 返回 HTTP 404 + `{"error":{"message":"device tunnel is offline","type":"resource_not_found_error"}}`（已实测）；映射成「设备离线，或电脑上已关闭远程控制」。
- relay 404 且不是上述文案：按普通 404 处理并刷新设备列表。
- `40401` 会话不存在：刷新列表并提示。
- `40901/40931` 会话忙 / 被其他进程占用：原样展示。
- `40001`：服务端 `msg` 原样展示。
- 10 MiB / 30 秒超限：明确提示「文件太大，relay 限制 10 MiB / 30 秒」。
- managed 登录失效、模型未配置：原样展示，提示去电脑上检查 Kimi 登录。

## Store 与 UI

### 认证 UI

- 设置页新增「Kimi Code」区：未登录显示「登录 Kimi」；已登录显示账号名/设备数 + 「退出登录」。
- 登录过程：加载 → 打开系统授权页 → 等待确认 → 成功/失败；取消要能回到未登录态。
- 不显示 user code（`verification_uri_complete` 自带）；扫码连接见 `2026-12-21-kimi-code-qr-pairing-design.md`。

### 设备选择

- 「添加电脑」先选 provider：OpenCode（现有配对页）或 Kimi Code（登录 + 设备列表）。OpenCode 流程原样保留。
- Kimi 设备列表：在线可选、离线置灰、下拉刷新、登录失效时给重新登录入口。
- 选中后写入 `RemoteServer` 并切过去；重复选同一设备只更新名称。
- 无在线设备时说明：电脑上运行 `kimi rc` 或打开桌面版「远程控制」，并保持联网。
- `unauthorized` 时的「重新配对」按 provider 分流：OpenCode 打开配对页；Kimi 打开设备列表（未登录先登录）。`RemoteConnectionBanner` 的文案不写死「配对」。

### capability 分支

- `HomeView.computerMoreItems`：`readReceipts=false` 不渲染 Catch Up。
- `RemoteSessionListView`：不渲染未读点/未读颜色。
- `RemoteControlView`：不渲染 Agent 区块；MCP 只读列表。
- `RemoteTranscriptView`：展开工具卡片显示 `input`。
- 诊断页：provider、server 版本、KAP 版本、relay 主机；探测文案不再写死「OpenCode」。

## 安全

- `refresh_token` 只进 Keychain（`kSecAttrAccessibleAfterFirstUnlock`），不写 UserDefaults、不打印日志。
- 授权页用 `ASWebAuthenticationSession`；token 靠轮询拿，不经过浏览器回调。
- 登出清凭证与 Kimi 设备；电脑端任务不受影响。
- 不把 refresh token 发给除 `code-rc.kimi.com` / `auth.kimi.com` 之外的任何主机。
- 明确提示：relay 能看到连接元数据；会话内容和文件由 relay 隧道转发。第三方客户端依赖官方服务，协议变更可能失效。

## 测试

### 单元

- `KimiAuthTests`：device authorization 解析、轮询状态机（pending/slow_down/denied/expired）、token 存储、刷新轮换写回、401 重试一次、登出清理。
- `KimiDeviceTests`：设备列表解码、在线/离线、生成 `RemoteServer`。
- `KimiMappingTests`：真实 fixture → `RemoteSession` / `RemoteMessage` / `RemoteTool` / 审批 / 提问 / compaction 错误对象。fixture 用本机实测的脱敏样例（meta/devices/turns/interaction/task），随测试入 repo。
- `KimiEventTests`：`turns` 快照、`item.delta`、`turn.*`、`session_event`、`interaction`、`task.*`、`item.output` 对象。
- `KimiRequestTests`：URL/body（含 relay 前缀、base64 图片、审批与提问应答）。
- `KimiTransportTests`：`FakeKimiTransport` 推帧，覆盖订阅、快照、增量、ping/pong、断线重订阅。
- `RemoteProviderMigrationTests`：旧 Keychain JSON（无 provider/deviceID）解码为 `.opencode`。
- `FakeRemoteAPI` 补新钩子；现有 Remote 用例保持通过。

### 集成

- `KimiTransport` 协议隔离 WS（`URLProtocol` 拦不到 `URLSessionWebSocketTask`）；生产实现 `URLSessionWebSocketTransport`。
- REST 用现有 `MockRemoteServer`（URLProtocol）加 `/api/v1/*` 路由；OAuth 用本地假 auth server 跑 device flow。
- 真机验收：电脑开 `kimi rc`，手机登录同一账号，选设备，跑一轮带工具、审批、图片、停止、文件的会话。

## 实施顺序

1. provider/deviceID 迁移 + 客户端工厂 + capabilities + `RemoteFormValue.selection` + `RemoteImage.remote`/`data` 可选化 + 工具输入渲染（OpenCode 行为不变，全量回归）。
2. `KimiAuthStore` + 登录 UI + Keychain + 刷新/登出。
3. `KimiDeviceClient` + 设备选择 + `info`/诊断。
4. `KimiClient` REST 只读：workspaces/sessions/turns/models。
5. `KimiTransport` + `KimiLive`：连接、`client_id`、ping/pong、订阅、快照、增量、重连。
6. 写路径：prompt/steer/cancel、审批、提问、inbox 对账、图片发送与历史图片懒加载（ref + LRU）。
7. 文件与任务：workspace fs list、fs:content 校验、task.list/output/stop。
8. capability UI、文档、真机验收与回归。

## 风险与待验证

- relay 的 `/v1/remote/devices`、`/devices/<id>/api/v1/meta`、WS 订阅与 10 秒 ping/pong 已在本机用真实账号实测通过；剩余风险是 relay 对长连接/大响应的策略，而不仅是鉴权。
- 子协议鉴权会把 refresh token 回显在响应头里（实测），因此只允许 Authorization header；代码层不要提供子协议开关。
- `agent_config.model` 期望 `kimi-code/k3.1-pro` 还是拼 provider；实现时用模型项 `model` 原值联调。
- relay HTTP 隧道 10 MiB / 30 秒：导出 ZIP、大文件预览可能失败；确认错误形态后给准确文案。
- 一个 step 多条 `assistant_message` 的合并顺序；真实会话常见时再拆。
- `turns` 快照深度：`has_more` 存在但默认轮数未定；过大则只保留最近 N 轮，更早走 REST。
- relay 是闭源服务，可能变更或限制第三方；版本门、错误提示、更新公告要能兜住。
- 区域：当前只按 `code-rc.kimi.com` / `auth.kimi.com`（用户 `region=cn`）。全球账号（`.ai`）后续再加，不阻塞本次。
- App 重装会换 deviceID，账号里可能残留旧设备条目并占用名额；v1 不做设备管理，必要时让用户在官方端清理。
