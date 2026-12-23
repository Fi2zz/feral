# KimiKit 独立包抽取与 Kimi Code / 本地 Chat 增强设计

- 日期：2026-12-23
- 状态：用户已授权全权实施（不再逐项询问；本地提交，**绝不 push 到 GitHub**，新包**不单独建 git 仓库**）
- 依据：Kimi Code 官方源码（tag `@moonshot-ai/kimi-code@2.11.0` checkout + 本机 2.10.2 二进制 SEA `main.cjs` 实测）与 Feral 当前 Swift 代码交叉核对。研究参考 checkout 在 `/private/var/folders/6_/sw1k0sy54mg3zv7jhysvrl000000gn/T/opencode/kimi-code-src`（临时目录，可能被清理，关键契约已写入本文与任务 brief，不依赖其长期存在）。

---

## 1. 产品与技术目标

1. **把 Kimi Code 相关协议与逻辑拆成独立 Swift Package**：`Packages/KimiKit`（与 `Packages/StreamTTSCore`、`Packages/ConversationKit` 同构），由 `project.yml` 通过 `path: Packages/KimiKit` 引用。包拥有独立 `Package.swift`、`README.md`、完整单测；**不建子仓库、不配 remote、不上 GitHub**。
2. **真正解耦**：`KimiKit` 零 Feral 反向依赖、零外部 SPM 依赖（纯 `Foundation` / `Security` / `CryptoKit`），同时支持 `iOS 17+` 与 `macOS 14+`，可直接用 `swift test --package-path Packages/KimiKit` 在 macOS 秒级跑全部单测。
3. **不改动本地 Chat 的 SwiftData 表名**：`KimiChatMessage`、`ChatAttachment` 是本地 Chat 的持久化模型（历史命名），**保持类名与表名不变**，继续留在 Feral。
4. **修掉 Kimi Code 接入的所有已核实线上 bug**，并落地源码里原生支持的高价值新功能。
5. **本地 Chat 同步落地高 ROI 改进**（滚动上下文压缩、链接正文抓取、技能胶囊、防重复搜索、子代理改进、智能标题与 Markdown 导出、reminder 注入与防串扰）。
6. 遵守 Feral 既有产品边界：不做 APNs/推送通知、Live Activity、Share Extension、全双工语音通话、Client Tools/屏幕共享、外接键盘快捷键、全量 i18n、Kimi `parentID` 独立子会话树、RuneKit 闭源依赖。子代理下钻沿用现有「同 session 内 `agent_id` 作用域」，`:btw` 做独立轻量旁路浮层，不开 `parentID` 树。

---

## 2. 包边界与目录结构

### 2.1 `Packages/KimiKit`（纯逻辑与网络，零 Feral 依赖）

```text
Packages/KimiKit/
├── Package.swift          # swift-tools 5.10，platforms [.iOS(.v17), .macOS(.v14)]，无外部 dependencies
├── README.md              # 包说明、模块图、如何在 macOS 跑 swift test、能力门与 relay 约束
└── Sources/KimiKit/
    ├── Models/            # JSONValue、KimiMeta/KimiCapabilities、KimiSession、KimiTurn、KimiItem、
    │                      # KimiOrigin、KimiToolDisplay、KimiAttachment、KimiMedia、KimiInteraction、
    │                      # KimiModel、KimiProfileState、KimiTask、KimiGoal、KimiTodoItem、KimiQueue、
    │                      # KimiSkill、KimiContextSummary、KimiGitStatus、KimiFileEntry、KimiUsage、
    │                      # KimiQuotaCard、KimiDevice、KimiPromptReceipt 等（全 public、Sendable、Codable 按需）
    ├── Core/              # KimiError（含 code/httpStatus/semanticStatus/details/分类）、KimiVersion（semver 数值比较）、
    │                      # KimiGates（11 capabilities + experimental_flags + 各特性最低版本 + endpointUnavailable 负缓存）、
    │                      # KimiRegion（.mainland=*.kimi.com，.global=*.kimi.ai）、KimiKeychain（自带 SecItem 封装）、
    │                      # KimiDate（ISO8601 带/不带毫秒）、KimiSubagentKey（session::agent 作用域 key，仅本地用）
    ├── Auth/              # KimiAuthStore（actor）：device-code 申请/轮询、refresh 轮换合并、bearerToken(forceRefresh:)、
    │                      # accessToken()、logout()、401 处理、区域切换持久化、/auth/exchange Cookie 流程
    ├── Transport/         # KimiHTTPTransport 协议 + URLSession 实现（支持自定义 headers、body Data 或文件 URL 流式上传+进度、
    │                      # 返回 status/headers/data 支持 200/206/304）；KimiWSTransport/KimiWSConnection 协议 +
    │                      # URLSession 实现（用 URLSessionWebSocketDelegate 的 didOpenWithProtocol 确认握手成功才返回！）
    ├── Net/               # KimiHTTPClient（origin 路由、Authorization Bearer refresh token、X-Request-Id、X-Kimi-Client-*、
    │                      # 超时覆盖、信封 {code,msg,data,details} 解码、data:null 时非0 code 也抛错、401 刷新一次重试）
    │                      # KimiRESTClient + Extensions：Sessions / Prompts / Interactions / Skills / Files(Fs) /
    │                      # Context / Usage(OAuth) / Projects / Devices / Admin / Capabilities / MCP
    ├── Live/              # KimiFrameDecoder（平铺 JSON → 强类型 KimiInboundFrame 枚举，未知折叠 .unknown(type)）、
    │                      # KimiLiveClient（actor）：25s 无帧看门狗、ping→pong、request_id、pending response 表+超时清理、
    │                      # subscribe 增量管理（desired agent_ids 集合，重连全量重订所有 agent 含子代理/btw）、
    │                      # 订阅失败区分永久码 [40001,40401,40930] 与临时码退避重试（不永久拉黑子代理）、
    │                      # task.watch/unwatch/stop/background + since_offset 断点续传与重连自动恢复 watch、
    │                      # 输出 KimiLiveEvent 流（.connected / .disconnected / .authFailed / .frame / .taskOutput）
    ├── State/             # KimiSessionReducer（纯 struct）：turns 按 ordinal 范围替换快照（不留 trailing 幽灵气泡）、
    │                      # item.removed/turns.removed、queue（只含 queued，绝不含 active）、todo（按 agent_id）、goal、
    │                      # tasks（按 task_id upsert + 保留近期 ended，绝不单帧覆盖全表）、interactions（pending upsert /
    │                      # ended 按 interaction_id 删除，带顶层 agent_id 归属）、agent 状态（含 profile_revision 防乱序，
    │                      # 断线重置 revision）、context（max_context_tokens 权威分母）、turn retry / outcome / notice
    │                      KimiTranscriptMapper：turns → [KimiTranscriptEntry]（完整映射规则见 §5）
    │                      KimiToolPresenter：特殊工具视图数据提取（TodoList/Skill/Write/Edit/Grep/Agent/NotifyUser/PlanReview/Goal/Cron）
    ├── Logic/             # 纯函数：KimiDiff（LCS 行 diff + 行号 + hunk）、KimiShellDanger（10 条危险命令正则）、
    │                      # KimiPlanReview（审批 body 构造）、KimiGoalLogic、KimiApprovalLogic、KimiQuestionLogic（必填校验、
    │                      # skipped、空多选保护、other_label）、KimiPromptBuilder（content 块/skills/agent_id/prompt_id 校验/
    │                      # 回执 aborted 判断）、KimiSkillExpander（$ARGUMENTS/$0/命名参数/无占位追加/XML 转义）、
    │                      # KimiCronParser、KimiSwarmCommand、KimiQRParser（支持 code-rc.kimi.com 与 .ai 及 /sessions/ 深链）、
    │                      # KimiDirectLinkParser
    └── Services/          # KimiDeviceService（列表走 /auth/exchange Cookie + Bearer 兜底 + KAP /remote-control/devices* 增删改停）、
                           # KimiUsageService（KAP /oauth/usage camelCase + kind:error 处理 + monthCode/extraUsage +
                           # 直连 api.kimi.com|api.kimi.ai 兜底 + 2.11 配额重置卡）、KimiDiagnostics（KimiLayerReport/Kind/Builder、
                           # KimiLiveStatus，从 Feral 迁入并补充 /auth models_ready 层）
```

### 2.2 Feral 主工程保留的桥接与 UI（`KimiKit` 只做协议与状态，UI 模型映射在桥接层）

`Feral/Core/Remote/Kimi/` 内只保留桥接文件（老协议实现文件全部删除或移入 `Packages/KimiKit`）：
- `KimiBridgeClient.swift`：`final class KimiBridgeClient: RemoteAPI, KimiFeatureAPI, @unchecked Sendable`，持有 `KimiKit.KimiRESTClient` 与 `KimiKit.KimiLiveClient`。把 `KimiKit` 模型映射为 Feral `RemoteSession`/`RemoteMessage`/`RemoteModelInfo` 等，把 `RemoteError` 与 `KimiError` 互转（**保留 `code`、`details`、正确 `statusCode`、attachment 失效码**）。
- `KimiBridgeLive.swift`：驱动 `KimiLiveClient`，内部为每个作用域（main、各子代理 `agent_id`、btw `agent_id`）运行 `KimiSessionReducer`，向 `RemoteMonitorStore` 产出 `RemoteEvent`（扩展后的枚举，见 §6）。
- `Feral/Core/Remote/KimiFeatureAPI.swift`：Kimi 专属能力协议（compact、continue、undo、queue move/steer、goal control、browse skills/activate、plan/permission/thinking profile、btw 生命周期、prompt prediction、file-history/git/fs:grep/fs:diff、context summary、设备管理、配额重置卡、AGENTS.md 读写、ui-preferences 置顶、会话导入 `sessions:importable`/`import`、AI 标题、批量归档、reload、url-metadata、worktree 操作等）。
  `extension RemoteAPI { var kimiFeature: (any KimiFeatureAPI)? { (self as? any KimiFeatureAPI) } }` —— `FakeRemoteAPI` 和 OpenCode `RemoteClient` **零改动**（测试需要时可让测试 fake 额外 conform `KimiFeatureAPI`）。

---

## 3. 已核实的 KAP 契约与硬约束（所有任务共同遵守）

### 3.1 协议版本与门控铁律

- `kimi_agent_protocol_version` 从 2.7 到 2.11 **恒为 `"1.0.0"`**。**绝不能**用它判断新特性是否存在。
- `server_version` 数值比较 `major.minor.patch`（`2.10.2` > `2.7`；Desktop 的 `server_version` 也是 core 版本如 `2.11.0`，`product` 为 `kimi-code-cli` 或 `kimi-code-desktop`）。`WS 40930` 是**磁盘日志 `wire.jsonl` 版本过新**（`WIRE_VERSION_TOO_LOW`），不是网络协议版本，不可重试。
- `meta.capabilities` 11 个 flag（2.11 全部硬编码 true；schema 仅 `feedback` optional，客户端全部按 `Bool?` 解码，缺失即视为 false/不支持，除非下面另有版本判断）：
  `websocket`, `file_upload`, `feedback`, `fs_query`, `mcp`, `tasks`, `interactions_list`, `session_wait`, `agent_close`(2.8+), `session_continue`(2.8+), `prompt_submit_ack`(2.11+)。
- `meta.experimental_flags: [String: Bool]`（含 `prompt_prediction`、`tower`、`notify_user`、`auto_review` 等，全部按字典 Optional 解码）。`meta.experimental_features` 可选解码。
- **版本/能力门速查表**（所有方法先过此门；404/405 非信封且非 relay 离线时才做 `endpointUnavailable` 负缓存）：

| 特性 | 最低版本 / flag | 关键注意 |
|---|---|---|
| `:continue` | `session_continue`（2.8.0+） | body `{}`；只从 main 续跑；错误 `40940`（不可续跑，非网络错） |
| `agents/{id}:close` | `agent_close`（2.8.0+） | `40939`（不可关闭）与 `40401` 当作「已关闭」幂等处理 |
| `GET /sessions?query=` | 2.8.0+ | 只匹配标题/last_prompt/精确 id；`<2.8` 必须本地过滤（2.7 会静默忽略 query 返回全量） |
| `POST /sessions` 的 `workspace_root` | 2.8.0+ | `<2.8` 只传 `cwd`（或先注册 workspace 传 `workspace_id`）；`>=2.8` 优先匹配「路径前缀包含目标目录的最近 managed workspace」同时传 `workspace_id`+`workspace_root`，避免落进 implicit `wd_*` 而脱离项目分组 |
| `/context/summary`, `/context/items` | 2.8.0+ | `limit` 1..500 |
| `/ui-preferences`（GET/PATCH/`:import`） | 2.9.0+ | 只动 `sidebar.pinned_sessions`、`sidebar.pinned_workspaces`（`add`/`remove` op），**不碰 `sidebar.pinned_order`**；带 `client_id` 忽略自己回显，`revision` 防乱序 |
| `profile_revision`（`/profile` 与 `agent` 帧） | 2.9.0+ | `>=` 已应用值才应用设置字段；**WS 每次断开重连必须清空已存 revision**（revision 源自服务端 `Date.now()`，重启可能回拨） |
| `worktree` 建会话 / `worktree:*` 操作 | 2.9.0+ | `tower_mode: true` **不能**在建会话时传（40001），只能建后 `/profile`；setup 期间只 hold 一条 prompt/skill，第二条报 `40943`（提示「已有一条指令等待 worktree 就绪」，不是普通失败） |
| `PUT /prompts/{prompt_id}` | 2.10.1+ | 2.7–2.10.0 **没有 PUT 路由**（首次会 404，应在 `meta` 拿到版本后**主动**对 `<2.10.1` 直接用 POST，不要每次重连白撞一次 404；仍保留首次 404/405 非信封降级负缓存）。`POST /prompts` 自 2.10.1 标 deprecated 但仍可用，legacy POST 会**阻塞到模型开始执行**（慢 hook/MCP >30s 经 relay 会 502/超时但电脑实际已跑，提示文案要如实说明可能已送达） |
| prompt 内嵌设置字段 `plan_mode`/`goal_objective`/`goal_control` | 2.10.1+ 被忽略 | 7 个设置字段全部 deprecated，统一走 `POST /profile` 的 `agent_config`（Feral 目前只发 model/swarm 在 profile 是对的，保持） |
| WS `queue` 帧、`queue/{id}:move`、`/prompts:steer`、queue `:abort` | 2.10.1+ | `POST /prompts:steer`（**单冒号**）body `{prompt_ids:[...]}` 是把已排队项提升为插话（与发新 steer `PUT .../prompts/{id}` `delivery:"steer"` 不同！）；撤回队列 `40402` 视为「已不在队列」幂等成功（本地删项+静默刷新，不弹错） |
| `:compact` 新响应 `{accepted_as, prompt_id}` 与 `pending_compaction` | 2.10.1+ | body `{instruction?, prompt_id?}`；排程不占普通 queue，显示在 `agent.pending_compaction`；取消用 `POST /prompts/{prompt_id}:abort` |
| `/mcp/entries:set-enabled`、`skills:set-enabled` | 2.10.1+ | 改的是配置文件（或标注重开/`:reload` 生效，以路由源码/返回提示为准）；MCP OAuth `:begin` 回调是电脑 localhost，**手机不做 OAuth 回跳闭环** |
| prompt body 上限 `41307` | 2.10.2+ 8 MiB（更早 **1 MiB** 且超限直接断连） | `41307` 为 HTTP 200 信封 `code:41307`，`details.limit_bytes`；`41301` 是上传文件过大。文案区分「消息内容（含图片 base64）过大」与「文件过大」，不要写死「relay 限 10 MiB」。优先用 `file_id` 图片块减小 body |
| `prompt_submit_ack`（PUT 即时回执） | 2.11.0+ | 响应 `{prompt_id, user_message_id, content, created_at, submitted:true, accepted_as:"turn"\|"steer"\|"queue"}`，**queued 才带 `status:"queued"`，永不带 `turn_id`**；准备期被 `:abort` 撤回返回 `{submitted:false, aborted:true}` → **必须按已撤回处理，绝不标 `.running/.sent`** |
| `/url-metadata` | 2.11.0+ | `GET /url-metadata?url=` → `{url, title: String?, site_name: String?}`；抓不到也回 `code:0` + null 标题 |
| `/oauth/quota-reset-cards*` | 2.11.0+ | `GET .../quota-reset-cards`、`GET .../{card_id}/eligibility`、`POST .../{card_id}/use`（路径段就是 `use`，无冒号）；外层信封 `code:0`，`data.kind` 为 `"ok"` 或 `"error"`！usage 的 error 字段是 camelCase `errorCode`，reset-cards 的 error 字段是 snake_case `error_code`（Optional 解码两者兼容） |
| `approval_detail` | 2.11.0+（Optional） | `request.approval_detail: {outcome:"escalated"\|"failed", risk?:"low"\|"medium"\|"high", reason}`（Auto Review 升级/失败理由） |
| `GET /sessions:importable`、`POST /sessions:import` | 2.10.0+（单冒号 URL） | 解决宿主 `visibility` 过滤：Desktop RC 下终端纯 `cli` 会话默认不可见。`importable` query `target=desktop\|cli`（按 `meta.product` 为 `kimi-code-desktop` → `"desktop"`，否则 `"cli"`），返回按目录分组列表；`import` body `{ids:[...], target}` |

### 3.2 WS 协议硬约束

- 路径 `/api/v1/ws`；relay 模式只用 `Authorization: Bearer <refreshToken>` header（**绝不**在 relay 用 subprotocol，会把 token 回显在响应头）；本机 KAP 支持 `Authorization: Bearer` 或 `kimi-code.bearer.<token>` subprotocol，直连自定义 origin 用 token/Auth。
- 平铺 JSON，**无 `data` 包裹层、无 `session_event` 外层 type、无 sequence/cursor 重放**。AsyncAPI 里的 `session_event` 只是 operation 名，线上全局会话帧就是 `type:"session"` `{change, session}`。relay `bridgeSockets` 原样转发 WS 文本帧。
- 服务端每 **10s** 发 `{"type":"ping"}`（无 nonce），客户端回 `{"type":"pong"}`。服务端 **20s** 无任何入站 JSON 即 close 1001。
- 除 `pong` 外所有上行帧必须带非空 `request_id`（否则 close 1008）。
- 上行 7 种：`subscribe`（`session_id, agent_ids?, debug_context?` 不要传 debug_context；`agent_ids` 增量添加不移除！重复订阅已订阅 agent **不重发 `turns`**；要移除须发 `unsubscribe` 带 `agent_ids`；不带 `agent_ids` 的 `unsubscribe` 退订整个 session）、`unsubscribe`、`task.watch`（`session_id, agent_id, task_id, since_offset?, tail_bytes?`，tail 默认 32768、上限 1 MiB）、`task.unwatch`、`task.stop`、`task.background`（`40933` 表示不可 detach）、`pong`。
- 下行关键帧（除 `response`/`ping` 外都带 `session_id, agent_id, event_created_at`）：
  - `turns` `{turns:[完整 Turn 含 items], has_more}`（订阅后最新 **10 轮**快照，必先于后续 `turn/item` 帧；但 `response`/pending `interaction`/`task.list`/`agent`/`context`/`queue` 可能**先于** `turns` 到）
  - `turn.started` / `turn.ended` `{turn: TurnHeader（不含 items，含 steps、outcome、end_reason、continuation、error、turn_number、prompt_ids）}`
  - `turn.updated` `{turn_id, step?, retry?}`（`retry` 省略表示清除重试状态）
  - `item.started` / `item.ended` `{turn_id, item}`（流式临时 `item_id` 在 `item.ended` 会变持久 id，必须以 ended 全文兜底；`item.delta` 的 `field` 有 `"text"|"input_text"|"output"`，`input_text` 初始化要用 item 的 `input_text`！）
  - `item.updated` `{turn_id, item_id, set}`（仅 running `tool_call` 浅合并，如 `fields`）
  - `item.removed` `{turn_id, item_id}`、`turns.removed` `{turn_ids: [...]}`（注意真实字段名是 **`turn_ids`** 不是 `removed_turn_ids`）、`turns.failed` `{code, msg}`
  - `notice` `{level:"info"|"warning"|"error", title, detail?, code?}`（不重放；常见 code：`model.not_configured`、`compaction.failed`、`provider.rate_limit`、`provider.auth_error`、`provider.connection_error`、`context.overflow` 等）
  - `agent` `{status:"idle"|"running"|"ended", compacting, compacting_started_at?, pending_compaction?, model?, missing_model?, thinking?, permission_mode?, plan_mode, swarm_mode, tower_mode, profile_revision?}`（全量替换该 agent 状态；非 main 的 `status:"ended"` 表示子代理/btw 已关闭）
  - `context` `{context_tokens, max_context_tokens?}`（`max_context_tokens` 是权威分母！）
  - `goal` `{goal?: {objective, status:"active"|"paused"|"blocked"|"complete", completion_criterion?, turns_used, tokens_used, wall_clock_ms}}`（无 goal 时省略 `goal` 键；**不含 budget 字段**；仅 main 下发）
  - `todo` `{items:[{title, status:"pending"|"in_progress"|"done"}]}`（订阅快照必发，每次变化与 undo 后全量替换该 `agent_id` 列表）
  - `queue` `{inputs:[{prompt_id, user_message_id?, content?, skills?, client_metadata?, created_at}], canceled_prompt_ids?}`（全量替换等待队列；`canceled_prompt_ids` 只含「被撤回」的，不含开始执行出队的）
  - `task.list` `{tasks:[...]}`（只含 running，全量替换该 `agent_id` 列表）、`task`（**平铺单任务字段**，`status:"running"|"ended"`、`outcome:"completed"|"failed"|"timed_out"|"killed"|"lost"`、`phase:"working"|"suspended"`、`child_agent_id`、`parent_tool_call_id`、`swarm_index`、`result_summary`、`error`、`description`、`command` 等）、`task.output` `{task_id, offset: Int(UTF-8 字节偏移), text}`（**只发给 `task.watch` 过的连接**；首块 `offset` 可能不等于请求 `since_offset`——若与本地缓冲尾偏移不符须以新块重建缓冲，不能盲拼）
  - `interaction` `{interaction_id, kind, status:"pending"|"ended", outcome?, request, response?, agent_id, tool_call_id?}`（订阅 ack 后重发全部 pending；`ended` 按 `interaction_id` 立即本地删卡，**绝不能把 ended 当新请求弹提醒**）
  - 全局（无需 subscribe 自动广播）：`session` `{change:"created"|"updated"|"archived"|"restored"|"deleted", session}`、`workspace`、`config`、`invalidated`（`kind:"models"|"plugins"` 提示重拉目录）、`event.capability.changed`、`event.host.changed`、`ui_preferences` `{revision, changed, client_id?}`。
- **重连恢复 = 全量重 subscribe + `turns` 快照替换该范围轮次**：保留本地 `ordinal < page.turns.first.ordinal` 的更早轮次消息，用快照 turns **整体替换其后全部**（**去掉 `mergeMessages` 的 `trailing` 保留**！本地未送达乐观消息由 outbox 的 `applyOutboxToMessages` 单独补回，不靠 trailing）；更早分页 `GET /sessions/{sid}/agents/{aid}/turns?before_ordinal=&page_size=`（服务端单页有 **1 MiB 上限**，可能返回少于 page_size 的轮数，以 `has_more` 为准）。

### 3.3 Relay 隧道硬约束（`packages/remote-control/src/remote-control.ts` 实证）

- 云端 `code-rc.kimi.com` 边缘服务端代码不在仓库内，但本机端隧道：
  - **无 HTTP method 白名单**（本机转发任意合法 method token），路径以单个 `/` 开头。云端是否放行 PUT/PATCH/DELETE 仍需客户端保留 `endpointUnavailable`（HTTP 404/405 且无 KAP `code` 信封且非 relay 离线错误，如 `device tunnel is offline` 永不判端点缺失）优雅降级。
  - 本机隧道剥掉客户端 `authorization`/`cookie`/`origin`/`x-kimi-access-channel` 等，注入本机 `server.token` 与 `x-kimi-access-channel: rc`。因此 `>=2.10.0` 上经 relay 创建的会话 `client_kind` 为 `cli/rc` 或 `desktop/rc`。
  - `HTTP_REQUEST_TIMEOUT_MS = 30_000`（socket **无字节活动空闲超时** → 502 空 body）且**响应整包缓冲不流式**：
    - `:wait` `timeout_ms` 必须钳制在 **`10000`–`15000`**（绝不传 60000）。
    - `fs:suggest` 必须 `stream: false`（NDJSON 流式经 relay 不会边收边到）。
    - `:predict-prompt` 服务端预算 20s（接近 30s，客户端超时可设 25s，失败/超时**不要重试轰炸**，每个 turn 最多尝试一次）；取消用同一 `prediction_id`。
    - 大文件下载、视频播放用 **`Range` 分段（每段 512 KiB–2 MiB）** 并支持 HTTP **206 / 304**；relay 透传 `Range` 请求头与 `content-range`/`etag` 响应头。
    - `/export` 导出的是**含电脑全局日志的诊断 ZIP**（`includeGlobalLog: true` 写死，`Content-Type: application/zip`），不是 Markdown！且打包慢经 relay 易 502。
  - 请求头块上限 64 KiB（超了 400 空 body），请求 body 上限 104 MiB，总并发内存保留预算 208 MiB（超了 400/503 空 body）。隧道自身 400/502/503 均为 **`Content-Length: 0` 无 JSON 信封** → 502/503 空 body 映射为「中转隧道超时或繁忙（远端任务可能仍在运行）」，outbox 按不确定送达处理，**不要盲目自动重发非幂等 POST**。
  - Fastify `maxParamLength = 256`：URL path 参数（如文件路径 wildcard、prompt_id）注意长度与逐段编码（`relPath` 按 `/` 分段 `addingPercentEncoding` 再拼 `:download`）。
  - 源码路由字符串里的 `::` 是 Fastify `find-my-way` 对字面冒号的转义写法，**真实 HTTP URL 一律单冒号 `:`**（官方测试明确 `/api/v1/fs:browse` 200、`/api/v1/fs::browse` 404）。

---

## 4. 数据与渲染关键契约（已核准）

### 4.1 Session / Turn / Item

- `Session`（2.11）：`id, workspace_id, workspace_root?, cwd, title, created_at, updated_at, activity("idle"|"turn"|"background"), pending_interaction?, last_turn_outcome?, archived?, archived_at?, last_prompt?, metadata?, git?:{branch?, pull_request?:{number,state,url}?}, worktree?, client_kind?, visibility?`。
  - **`directory` 必须 `cwd` 优先**（`workspace_root` 是项目根，`cwd` 才是会话实际运行目录，worktree/子目录会话两者不同）。
  - `activity == "background"` 表示主轮结束但后台任务仍在跑（显示「后台运行中」徽标，不要当完全空闲，也不要触发全量 refresh 风暴）。`activeSessionIDs` 由刚拉到的 `sessions` 一次计算，不要额外再拉一遍全量 `sessions`。
- `TurnHeader`：`turn_id`（字符串）、`ordinal`（0 起分页序号）、`turn_number?`（引擎数字轮号，file-history 与 predict-prompt 用它）、`kind`（`"agent"`|`"system"`——`kind=="system"` 的 turn 起止**不改变主会话 working 状态**）、`status`、`outcome?`、`end_reason?`、`continuation?`（`"turn"` 表示紧接下一轮，不该闪「已结束」并全量 refresh）、`error?: {code, message, status_code?, request_id?, retryable?, provider_error_code?}`、`retry?`、`usage?`、`steps`、`prompt_ids?`。
  - `retry`：`{attempt, next_attempt, max_attempts, delay_ms, error?}`（`turn.updated` 或 turn header 里；限流 429 重试全靠它显示）。
  - 空 `items` 的失败轮（2.11 hook 拦截产生 `outcome:"failed"`, `end_reason:"blocked"`, `error.message` 带原因）必须合成错误卡片行，**不能凭空消失**。
- Transcript item 共 **6 种 `type`**：`user_message`、`assistant_message`、`reasoning`、`tool_call`、`notification`、`system`。
  - `user_message`：`origin` 8 种（`user` / `skill{name,path?,args?}` / `plugin_command{plugin_id,command,args?}` / `cron{job_id,schedule,recurring,coalesced_count,stale}` / `hook{hook_event}` / `goal` / `retry` / `system`），另有 `placement`（`opener`|`steer`）、`skills:[{name,path?,args?}]`、`prompt_ids`、`text`、`attachments`。
    - 显示规则：`skill` 来源只显示 `origin.args`（空则 `/skill名`）+ skill 徽章（**绝不把展开后的几千字 SKILL.md 塞进用户气泡**）；`plugin_command` 只显示 `origin.args` + `/cmd` 徽章；`goal` 且 `text` 为空渲染「目标续跑」分隔行（**不画空气泡**）；`cron` 渲染定时任务触发卡（显示 schedule/recurring/`coalesced_count`>1 提示合并/`stale` 7 天到期提醒，不冒充用户本人发言）；`hook` 加 hook 标记；`placement == "steer"` 显示「插话」小标签；`skills` 数组显示技能胶囊。
    - 附件 `kind`: `image|video|audio|file`，`file_id?`, `url?`, `name?`, `media_type?`, `size?`：MIME 缺失时按 kind/后缀推断（**不要图片一律写死 jpeg、视频变 octet-stream**）；`size` 解进 `byteCount`；非图片有 `file_id` 也可点击下载；`url` 为 `data:` 解码 base64；图片 `file_id` 走 `/sessions/{id}/media/{file_id}`。
  - `assistant_message`：`text`、`step_index?`、`debug?: {model?, usage?, finish_reason?, timing?...}`（**从 `debug.model` 填模型名**，修掉每轮底部模型名恒 nil）；`reasoning` 另有 `duration_ms?`。
  - `tool_call`：`name, stage?("input"|"awaiting_approval"|"executing"), input?, input_text?, display?, output?:String, error?:String, media?:[{kind,file_id?,url?,media_type?}], note?, fields?, task_id?, interaction_id?, agent_refs?:[{agent_id, role?, swarm_index?, task_id?}], outcome?`（注意 outcome 在 item 上还是 status 上以源码解码为准，Feral 原代码同时解了 outcome/status 做判断——保留兼容）。
    - `outcome` 失败集合必须包含 **`interrupted`**（`failed/cancelled/canceled/denied/killed/timed_out/lost/interrupted` 都不是成功）；`error` 字段单独展示为红色错误文本（不混进普通黑色 output）；`stage == "awaiting_approval"` 显示「等待审批」而非「运行中」。
    - **`tool_call.media` 渲染成图片/视频缩略图卡**（`ReadMediaFile` 与 Computer Use / Browser 插件截图的载体！）。`note` 显示补充说明；`fields` 里 `mcp.oauth.authorization_url` 显示可点击授权链接，`fields.task` 关联子代理状态。
  - `notification`：`notification_id, title, body, severity("info"|"warning"|"error"), notification_type, source:{kind,id}, task_id?, output?:{file?,preview?,bytes?,truncated?}, answer?:{answers,note?}` → 渲染成「后台任务/通知卡」（severity 配色、标题正文、`output.preview` 预览与截断提示、有 `file` 时提供查看完整输出入口、显示 `answer`），不再压成一行灰字。
  - `system`：`kind:"compaction"`（`trigger`, `outcome`（**在 compaction item 顶层**，`completed`/`failed`）、`tokens_before`, `tokens_after`, `summary`, `error`）→ 成功显示「上下文已压缩 · 120k → 18k（自动/手动）」可展开 `summary`，**失败红色显示「上下文压缩失败：原因」**；`kind:"fork_boundary"`（`source:"btw"|"fork"`）显示「旁路对话起点 / 分叉起点」分隔线（不是「系统消息」）。
- `ToolInputDisplay` 13 种 `kind`（`KimiToolDisplayDTO` 全部覆盖解码）：`command`(`command,cwd?,description?`)、`file_io`(`operation:read|write|edit|glob|grep, path, detail?, content?, before?, after?`)、`diff`(`path,before,after,hunks?`)、`search`(`query,scope?`)、`url_fetch`(`url,method?`)、`agent_call`(`agent_name,prompt,background?`)、`skill_call`(`skill_name,args?`)、`todo_list`(`items:[{title,status}]`)、`task`、`task_stop`、`plan_review`(`plan, path?, options?:[{label,description}]`, 历史 item 里另带 `review?:{state, selected_option?, feedback?}`)、`goal_start`(`objective, completionCriterion?, mode?`)、`generic`(`summary, detail?`)。
  - 工具展示要点：`Write` 显示 `content`（审批也显示 `content` 全绿 diff！）；`Edit` 用 `KimiDiff` LCS 真 diff（带行号、红绿配色，不要 before 全 `-` after 全 `+` 的假 diff）；`Grep` 搜索词在 `input.pattern`；`Agent` 短标题用 **`input.description`**（不是长 `prompt`），`resume_agent_ids` 是字典也要兼容；`Skill` 用 `skill_name`+`args`（不再退回原始 JSON）；`TodoList` 用 `display.items`（或 `input.todos`）；`NotifyUser` 从 `input.title`/`input.message` 提取（`output` 只是固定英文回执 `"Update shown to the user."`——若 output 是该回执且 input 有 message，在会话流直接显示进展卡！）；`CronCreate/List/Delete` 用 `KimiCronParser` 解析输出 `key: value` 块。
  - 实时 item 事件（`item.started`/`item.ended`/`item.updated`）不再只放行 `tool_call`：对 `system`/`notification`/`user_message` 等非 delta 类型在 `item.ended` 触发防抖（300ms）的最新页增量拉取或直接本地插入，保证 compaction/桌面 steer/cron 触发实时可见。

### 4.2 审批与提问（Interaction）

- 只有 `approval` 与 `question` 两种 `kind`。顶层字段有 `interaction_id, session_id（根会话）, agent_id（发起者 agent！）, tool_call_id?, created_at`。
- **子代理归属铁律**：UI 归属判断用 scoped key `sessionID::agent_id`（`agent_id` 为 `"main"` 或 nil 时归根 sessionID），让子代理卡正确显示「等待你的输入」、子代理下钻 sheet 能看到该子代理的审批卡；**回复请求的 URL path 仍用原始根 `session_id`**（`POST /sessions/{rootSessionID}/interactions/{interaction_id}`）。
- `approval` 请求 `request`: `{tool_name, action, tool_input_display?, approval_detail?, expires_at}`。
  - 回复 body：`{kind:"approval", decision:"approved"|"rejected"|"cancelled", scope?:"session", feedback?, selected_label?}`。
  - **`ExitPlanMode`（`tool_name == "ExitPlanMode"` 或 display kind `plan_review`）专用审阅卡**（规则源自 `exitPlanModeReview.ts`）：
    - 批准默认：`{kind:"approval", decision:"approved"}`
    - 批准并选方案：`{kind:"approval", decision:"approved", selected_label: "<option.label>"}`
    - 要求修改（继续改方案、保持 plan mode、不停 turn）：`{kind:"approval", decision:"rejected", selected_label:"Revise", feedback:"<意见>"}`（feedback 非空即触发 Revise 语义）
    - 拒绝并退出 Plan（退出 plan mode 且 `stopTurn:true`）：`{kind:"approval", decision:"rejected", selected_label:"Reject and Exit"}`
    - 稍后决定/搁置（保持 plan mode 不停 turn）：`{kind:"approval", decision:"cancelled"}`
    - **严禁对 Plan 传 `scope:"session"`**（`reviewable: 'never'`，无意义）。光秃秃 `decision:"rejected"` 不带 feedback/label 会 `stopTurn:true` 强行终止当前轮——普通卡「拒绝」给普通工具用没问题，Plan 卡绝不能把「改方案」映射成光秃拒绝。
  - `CreateGoal` 非 auto 权限模式审批（display `goal_start`）按钮：「按当前权限模式开始」（`approved` 无 label）、「以 Ask When Needed 开始」（`approved, selected_label:"yolo"`）、「以 Never Ask 开始」（`approved, selected_label:"auto"`）、「拒绝」（`rejected`）。
  - 普通审批卡补全：完整 `command`（可展开全部，不 `lineLimit(4)` 硬截断）+ `cwd` + 危险命令红色胶囊（`KimiShellDanger`）+ `approval_detail` 风险徽章与 reason + `expires_at` 倒计时 + 「允许时附言」可选（`feedback` 在非空时带上）+ `cancelled`（「稍后决定」次级按钮，不中断 turn）。
  - 错误码：只有 `code` ∈ `[40902, 40404, 41001, 41002]`（或 `code == nil` 时 HTTP 410 / 409）才算「已处理或已过期」；**`40901`/`40931` 绝不删审批卡**。
- `question` 请求 `request.questions`（1–4 题）：`{id, question, header?, body?, options:[{id,label,description?}](2–4个), multi_select?, allow_other, other_label?, other_description?}`。
  - 单选和多选都展示每个 option 的 `description`（现在单选用 Picker 把 description 全丢了！）；`body` 渲染 Markdown；自定义「其他」用 `other_label`（缺省才回退「其他…」）。
  - 回复 `answers` 每题：`{kind:"single", option_id}` / `{kind:"multi", option_ids:[非空至少1个]}`（**空数组改发 `{kind:"skipped"}`**）/ `{kind:"other", text}` / `{kind:"multi_with_other", option_ids:[非空], text}` / `{kind:"skipped"}`；整体取消 `{dismissed:true}`。每题支持「跳过」；未答必填题不能静默省略成空 answers（未答单选/多选提供跳过按钮，点「提交」时未作答题目发 `skipped`）。可带 `method:"click"`。

### 4.3 Profile（设置/思考档/权限/Plan/Swarm/Goal）

- `POST /api/v1/sessions/{id}/profile` body `{title?, agent_config?: {model?, thinking?, permission_mode?, plan_mode?, swarm_mode?, tower_mode?, goal_objective?, goal_control?}}` → `data: {session, agent}`。
  - **`metadata` 非空会整体替换**——切设置绝不带 `metadata`。
  - `thinking` 是非空字符串（`'off'` 或 effort 字符串如 `'low'|'medium'|'high'|'max'|'xhigh'`）；可选档从 `/models` 的 `support_efforts?: [String]`、`default_effort?: String`、`capabilities?: [String]` 推导（含 `always_thinking` 时不给 `off`）。**不要发 `'on'`**（要映射成 `default_effort` 或第一个可用档）。无 `support_efforts` 的老目录不强行开放档位（或按 `capabilities` 含 thinking 给 `off`+默认档，保守起见按 `support_efforts` 非空才展示下拉）。
  - `permission_mode` 枚举：`'manual'`（UI「每次询问 / Always Ask」）、`'yolo'`（UI「必要时询问 / Ask When Needed」，危险命令/敏感文件/提问/Plan 退出仍问）、`'auto'`（UI「完全自动 / Never Ask」，不弹工具审批和提问，但 Plan 退出仍问）。切到 `auto`/`yolo` UI 给风险说明，`auto` 二次确认。
  - `plan_mode` 只能 main agent 切（`agent_config.plan_mode: Bool`）；开 plan 时可同时带 `tower_mode:false`。
  - Goal `agent_config`：`goal_objective:"..."`（创建，已有 goal 报 `40913`）、`{"goal_objective":"新目标","goal_control":"edit"}`（编辑）、`{"goal_control":"pause"|"resume"|"cancel"}`（错误 `40914`–`40920` 给准确中文说明；`cancel` 会同时中断正在跑的 goal turn，UI 明确告知）。设置 Goal 时同时带 `plan_mode:false, tower_mode:false` 解除互斥。**`/goal` 文本发给模型不会生效**，若拦截 `/goal pause` 等需本地转 profile 调用；`/goal next` 是 TUI 本地文件队列，**不做**。

### 4.4 文件 / Git / Diff / 历史改动

- **会话级文件系统**（优先于 `/workspace/fs:list` 与裸 `/fs:content`，因为会话级按会话 `workDir` 与实际 environment 解析，对 worktree/子目录更准确）：
  - `POST /api/v1/sessions/{sid}/fs:list` body `{path:".", depth:1..10, limit:1..1000(默认200), show_hidden:false, follow_gitignore:true, sort:"type_first"|"mtime_desc"|..., include_git_status:Bool}` → `{items:[{path,name,kind:"file"|"directory"|"symlink", is_directory?, git_status?, size, modified_at, mime?, language_id?, is_binary?, child_count?}], truncated}`（目录判断 `kind == "directory" || is_directory == true`；`truncated` 在 UI 提示「仅显示前 N 项」）。无 session 目录浏览仍用 `/api/v1/fs:browse`（单冒号）与 `POST /api/v1/fs:mkdir`（单冒号）。
  - `POST .../fs:read` `{path, offset?, length?(<=10485760), encoding?:"auto"}` → `{path, content, encoding, size, truncated, etag, mime, language_id?, line_count?, is_binary}`。二进制不直接抛「不是文本」，支持按 base64/下载预览。
  - `POST .../fs:search` `{query, limit?, include_globs?, exclude_globs?, follow_gitignore: true（必须显式传 true！默认 false）}` 或 `/workspace/fs:search`（body 加 `workspace`）→ `{items:[{path,name,kind,score,match_positions}], truncated}`（gate `fs_query`）。`fs:suggest` 同理且 `stream` 恒 `false`。
  - `POST .../fs:grep` `{pattern, regex:false, case_sensitive:true, include_globs?, exclude_globs?, follow_gitignore:true, max_files:200, max_matches_per_file:50, max_total_matches:5000, context_lines:2}` → `{files:[{path, matches:[{line,col,text,before,after}]}], files_scanned, truncated, elapsed_ms}`（错误 `FS_GREP_TIMEOUT`）。
  - `POST .../fs:diff` `{path, root?}` → `{path, diff /*真实 unified diff*/, truncated}`（`40908` git 不可用降级）。
  - `POST .../fs:git_status` `{root?, paths?, include_pull_request:true, include_untracked:true}` → `{branch, ahead, behind, entries:{path:status}, additions, deletions, pullRequest?:{number,state,url}, upstream?, head?, detached?, pull_request_status?, pull_request_error?}`（session 对象上的 `session.git` 也可轻量先用）。
  - `GET /api/v1/sessions/{sid}/fs/{relPath}:download` 与 `GET /api/v1/files/{file_id}`、`GET /api/v1/sessions/{sid}/media/{file_id}`：支持 `Range`（206 + `Content-Range`）与 `If-None-Match`（304）。普通 prompt 文件附件下载走 `/files/{file_id}`（`41003`/`40407` 为已过期/不存在）。
- **每轮文件改动（`file-history`，仅 main agent）**：
  - `GET /api/v1/sessions/{sid}/file-history/changes?turn_number=<Int>` → `{changes:[{path, status:"added"|"modified"|"deleted", additions, deletions, binary?, oversize?}], recorded}`。
  - `GET .../file-history/content?turn_number=<Int>&path=<path>&phase=start|end` → `{content:{version, content?, binary?}?}`。客户端用 `KimiDiff` 对 start/end 内容生成 diff；`recorded == false` 或 `turn_number == nil` 时回退 `fs:diff` 或隐藏。
- `:undo`：`POST ...:undo` body **`{"turn_id": "<字符串 turn_id>"}`**（不要传 count 代替 turn_id）→ `{removed_turn_ids}`；`40911` 时 `data` 里可能带 `{reason, requested_count, undoable_count}`（注意 envelope `data` 非空但 code 非 0，decoder 不能因 data 结构特殊就丢 code！）。UI 确认框明示「将从对话上下文移除该轮及其后 N 轮（不可恢复），**不会回滚代码文件改动、不回滚定时任务**」，撤销成功后把被撤首条用户文本**放回草稿箱（不自动发送）**，并处理 WS `turns.removed` 防止消息复活。可撤 opener 条件：`kind=="agent"`、`placement=="opener"`、`origin.kind ∈ {user, skill, plugin_command}`。
- `:fork`：`POST ...:fork` `{title?, turn_index?}`。注意 `turn_index` 是引擎数值 turn.id（对应 `turn_number` 候选，不是字符串 `turn_id` 也不是 `ordinal`），未实测前默认只传 `title`（或实测确认后再传 `turn_number`），整会话 fork 不传 `turn_index` 安全。fork 超时/502 后先查列表确认是否已创建成功，不盲目重复 fork。

### 4.5 其它端点速查

- `POST ...:takeover` `{}` → `{taken_over:true}`。`40931 SESSION_OCCUPIED` / `40932 SESSION_STALE` 的 `details` 保留（holder 信息）；outbox 遇 `40931` 标专属「会话被占用」状态，给「接管并重发」（`:takeover` 后用**原 prompt_id 原 body** 重发 `PUT`）与「仅重试」。官方流程：第一次 40931 确认重发原请求，第二次仍 40931 调 `:takeover` 后重试。
- `:wait`：`POST ...:wait` `{timeout_ms}`（≤15000）→ `{session, pending_interactions, timed_out}`（gate `session_wait`）。用于 WS 多次连接失败时的 HTTP 降级唤醒通道。
- `:predict-prompt`：`POST ...:predict-prompt` `{prediction_id: UUID字符串, expected_turn_id: Int(优先 turn.turn_number ?? ordinal)}` → `{prediction: String?}`；取消 `POST ...:cancel-prompt-prediction` `{prediction_id, reason?}`。Gate：`meta.experimental_flags["prompt_prediction"] == true`。不启用时 HTTP 200 返回 `prediction:null` 静默隐藏。触发条件：末轮 `outcome == "completed"`、15 分钟内、会话 idle 无 queue/后台通知/pending interaction、非 plan mode。UI 胶囊：**点主体填入草稿（不自动发）**，右侧独立小发送图标可一键直接发。
- 队列：
  - `GET /prompts` 返回 `{active, queued}` —— **inbox 只放 `queued`**，**绝不把 `active` 放进 inbox 第一个**（现在 Feral 把 active 塞 inbox 导致用户点「撤回」直接 `:abort` 杀掉正在生成的轮次！）。
  - 重排 `POST .../agents/{agent_id}/queue/{prompt_id}:move` body `{before_prompt_id?}`（省略到队尾）；队列撤回 `POST .../agents/{agent_id}/queue/{prompt_id}:abort` 或 `/prompts/{id}:abort`（`40402` 幂等成功）。
- Skills：
  - `GET /api/v1/sessions/{sid}/skills` → `{skills:[{name, description, path, source, type?, disable_model_invocation?, scopes?}]}`（未激活冷会话报 `40401` 时回退 `GET /workspaces/{wid}/skills`；`scopes` 存在且不含 `"web"` 可降权/过滤；`disable_model_invocation` 不影响用户手动调用）。
  - 激活两种：`POST /sessions/{sid}/skills/{name}:activate` body `{path?, args?, prompt_id?(客户端自己生成合规 id 放进 body，兼容 2.10.2 响应无 prompt_id), attachments?}`（附件键是 `attachments`）；或在普通 `PUT /prompts/{id}` body 里带 `skills: [{name, path?, args?}]`（混合文字+skill 推荐用这个，UI 用户气泡仍干净显示 skill 徽章+args）。激活返回 `held:true` 说明 worktree 未就绪被暂存；`40943` 提示已有一条等待项；`40415` skill 不存在/禁用，`40912` 不允许手动调用。
- 设备管理（解决账号约 3 台设备配额占位）：
  - 云端设备列表 `GET /v1/remote/devices`：官方用 `POST {authOrigin}/auth/exchange` `{access_token, refresh_token, expires_in}` 换 Cookie（401 只重新 exchange Cookie **不轮换 OAuth refresh token**），带 Cookie 请求 `/v1/remote/devices`；Feral 现有 Bearer refreshToken 直连可用作兜底。设备字段含 `max_devices`。
  - 管理走 **KAP 本机代理路由**（复用 KAP 信封与隧道，避免云端对 PATCH/DELETE 鉴权头限制）：`GET /api/v1/remote-control/devices`、`PATCH /api/v1/remote-control/devices/{id}` `{alias}`、`POST .../{id}/deactivate` `{}`、`DELETE .../{id}`。云端失败会包成 `code:50001`（message 含原因）。若删的是当前 KAP 本机设备会停掉当前 RC 隧道——UI 明确警告「将断开当前电脑的远程控制连接」。
- 用量与诊断：
  - `GET /api/v1/oauth/usage?provider?` → `data.kind == "ok"` 时 `data.quota.usages`（**camelCase**：`limit5h, limit7d, monthTotal, monthCode`，各含 `usedRatio`, `resetAt?`）与 `data.quota.extraUsage`（`{balanceCents, totalCents, monthlyChargeLimitEnabled, monthlyChargeLimitCents, monthlyUsedCents, currency}` 或 null）；`data.kind == "error"` 时读 `data.message`（抛错，`status` 401/403 判登录失效）。直连兜底 `https://api.kimi.com`（global 区 `https://api.kimi.ai`）`/coding/v1/usages` 同时补 `limit_month_code` 与 `boosterWallet`（若直连返回含此字段，Optional 解码）。
  - `GET /api/v1/auth` → `{models_ready: Bool, providers_count: Int, managed_provider?: {name, status}}`：加入连接诊断「电脑模型账号就绪」层（`models_ready == false` 或 status 非 `authenticated` 时提示电脑需重新登录模型账号，而不是显示全绿）。
- 小工具：
  - `POST .../title/generate` `{force?:true}` → `{title}`（`40923` 静默轻提示，不报错弹窗）。
  - `POST ...:reload` `{}` → `Session`（`40901` 忙提示）。
  - 批量 `POST /api/v1/sessions:archive` / `:restore` body `{ids:[...]}` → `{results, succeeded:Int, failed:Int}`（`failed` 是**数字计数**）。
  - 全局 `AGENTS.md` 读写：`GET /api/v1/fs:content?path=<绝对路径>`（先 `GET /api/v1/meta` 拿 `home_dir` 拼 `home_dir + "/AGENTS.md"`，支持 `ETag`；从 `X-...` 或内容算 `revision`——注意 `PUT` 的 `revision` 参数要求 `^[0-9a-f]{64}$` 即**内容的 SHA-256 hex**，用 `CryptoKit.SHA256` 算本地读到的原始 UTF-8 字节哈希！）→ `PUT /api/v1/fs:content?path=...&revision=<64位sha256或missing>`，`Content-Type: text/plain`，body 为 UTF-8 文本 → `{revision}`；`412`（`FS_CONTENT_CHANGED`）提示「文件在电脑上已被修改，请重新加载后再保存」。白名单仅 `homeDir/AGENTS.md`（`FS_WRITE_NOT_ALLOWED` 403）。在 Kimi 设置页提供「全局指令（AGENTS.md）」编辑入口。
- Context 与配额 token：
  - `context` WS 帧 `context_tokens` + `max_context_tokens` 优先；`GET .../context/summary` 返回 `groups:[{role, count, tokens}]` 做构成堆叠条。
  - `turn.usage` / `step.usage` / `item.debug.usage`：`{input_other?, output?, input_cache_read?, input_cache_creation?}`（以 schema 字段为准），轮次底部可显示本轮 token 用量。
- `/mcp/servers` 状态显示修正：`config.enabled == false` 显示「已停用」，其余显示「已启用（配置）」，**绝不显示 `"connected"`**（因为该接口只返回配置不含运行时连接状态）；真实状态可选 `POST /mcp/servers:inspect` 或 `GET /mcp/auth-statuses`。Kimi 的 `RemoteCapabilities.mcp` 开关如开放，走 `/mcp/entries:set-enabled`（2.10.1+ gate）并标注「配置开关」，不贸然改 provider 级隐藏策略（先修正状态文案即可，开关入口放高级设置）。
- `searchSessions` / 全局搜索入口：UI 搜索框提示「仅匹配标题或最近一条消息」；`<2.8` 本地过滤。

---

## 5. 其它源码考古注意事项（避免走弯路）

- **Tower**：实验 flag `tower`（`tower` mode 工具在进程启动时加载 flag 决定，改了需重启进程）。KAP **没有 Tower 专用 WS 帧或 REST 路由**，状态在电脑 `.tower/` 目录内部文件里，`TowerExec` 跑 JS 编排脚本。与 Plan/Goal/Swarm 互斥。因此**不做原生 Tower 依赖图/投票面板**；只做 `tower_mode` 开关（放实验高级选项，gate `experimental_flags` 有 tower 或按 profile 返回 `tower_mode` 支持）与 `TowerExec` 代码块高亮/折叠展示。
- **Cron**：KAP **无 cron REST 路由与 WS 帧**。只做：① `origin.kind == "cron"` 触发卡；② `CronCreate/List/Delete` 工具输出解析卡；③ Cron 卡片「让 Agent 取消此任务」按钮（发送 prompt `请调用 CronDelete 删除 id 为 <id> 的定时任务，不要做其他事` 放进草稿或直接发送并走审批，文案说明需 Agent 执行）；不做伪装成权威实时的 cron 管理列表。Cron 任务不受 `:undo` 回滚、fork 不带 cron、周期任务 7 天 stale 后自动删、合盖错过触发合并为一次（`coalesced_count`）。2.11 后台 Bash 取消默认 10 分钟超时、完成通知内联 ≤2 KiB 预览（正好用 `notification` 卡展示）。
- **Prompt Prediction**：`expected_turn_id` 服务端比对引擎轮号（`turn.turn_number`），官方传 `ordinal` 在压缩插入 system turn 后会错位——Feral 传 `turn.turn_number ?? ordinal`（更稳）。每轮只试一次。
- **WaitFor 工具 2.11 退役**：新会话不再提供 `WaitFor`，历史会话仍可能有 → 工具列表正常显示为普通工具即可（容忍 `deprecated_tool_called` notice）。2.11 用 `TaskOutput(timeout: 0...1500)` 接管等待。
- **Kimi 没有的能力继续不硬塞**：跨会话 memory 引擎（Kimi 本身没有，偏好靠 `AGENTS.md` 或本地确认式记忆）、`/goal next` 队列、MCP 手机 OAuth 回调闭环、`hosts` 跨 SSH 主机聚合代理（`/api/v1/hosts/{id}/proxy` 暂缓，最多诊断显示）。

---

## 6. 对 Feral 共享模型的最小增量扩展（保持 OpenCode 与 `FakeRemoteAPI` 兼容）

为减少 2493 行 `RemoteMonitorStore` 的扰动，共享类型采用**可选字段/带默认值扩展 + 新增 `RemoteEvent` case（switch 处用 default 或补齐）**方式：

1. `RemoteModels.swift`：
   - `RemoteServerInfo.capabilities: KimiCapabilities?` → 改用 `KimiKit.KimiCapabilities`（公开 struct，`Bool?` 字段，`Equatable, Sendable`，加 `KimiGates` 计算能力布尔）。`RemoteModels` 改 `import KimiKit`。
   - `RemoteCapabilities` 按设备 `meta.capabilities` + `server_version` 动态计算（不再只有写死的静态 `.kimiCode` 一份，静态值作未连上时初值；`commands`、`fileFind`、`turnDiff`、`mcp` 等按实际能力放开，Kimi `globalTextSearch` 仍为 false 但会话标题搜索单独按版本提供）。注意 `HomeView.swift:202` 的 `canSearch` 若写死检查改为允许 Kimi（看现状是 `store != nil`，保留并靠提示文案说清搜索范围）。
   - `RemoteModelInfo`：Kimi 映射时设 `catalogID = dto.model`（完整 alias），`providerID` 修正（`/models` 的 `provider` 是 providerId 如 `managed:kimi-code` 或 `kimi-code`），保证 `RemoteModelInfo.id`（`providerID/modelID` 拼接逻辑）**不产生 `kimi-code/kimi-code/...` 双前缀**（最稳：给 `RemoteModelInfo` 增加可选 `explicitID: String?` 并让 `id` 优先取 `explicitID`，Kimi 设 `explicitID = dto.model`；本地缓存旧值兼容 Codable decodeIfPresent）；`switchModel` 后本地写 `sessions[i].model = model.modelID`（alias），不写拼接 `id`。`variants` 填 `support_efforts`，`defaultVariant` 或选中态读 `agent.thinking`。
   - `RemoteTool` 扩展默认 nil 的可选字段：`stage: String?`, `media: [KimiToolMedia]`, `note: String?`, `fieldsJSON: String?`, `displayKind: String?`, `diffText: String?`（LCS 真 diff 字符串）, `writeContent: String?`, `skillName: String?`, `shortSummary: String?`, `todoItems: [KimiTodoItem]`, `planMarkdown: String?`, `reviewState: String?`, `reviewSelected: String?`, `reviewFeedback: String?`, `activityKind: ...`（现有 `RemoteActivitySummary` 补 `websearch`/`fetchurl`/`readmediafile` 归类，修 `fetchurl` 不在 `.fetch` case 的问题）。
   - `RemoteMessage` 扩展可选字段：`turnID: String?`, `turnNumber: Int?`, `ordinal: Int?`（用于 undo/turn diff/删除帧定位）、`turnOutcome: String?`, `endReason: String?`, `noticeLevel: String?`, `badge: String?`（如「插话」「Skill · xx」「定时任务」「目标续跑」「子代理 · xx」）, `progressTitle: String?`（NotifyUser 进展卡标题）, `severity: String?`（notification 配色）, `previewText: String?`（notification `output.preview`）, `summaryMarkdown: String?`（compaction 摘要）, `diffFiles`/`tokenUsageText` 等；新增 `RemoteRole` case 要慎重（Swift switch 多处穷举！**优先复用现有 `.user/.assistant/.system` role + `badge`/`kind` 字段**，避免给 `RemoteRole` 加 case 引发全项目编译风暴）。
   - `RemotePermissionRequest` 扩展可选字段：`sourceAgentID: String?`（真实发起 agent）、`scopedSessionKey: String?`（`session::agent` 本地归属 key，URL 回复仍用 `sessionID` 根 ID）、`displayKind: String?`, `writeContent: String?`, `diffText: String?`（预计算 LCS diff）, `cwd: String?`, `planMarkdown: String?`, `planOptions: [KimiPlanOption]`, `approvalRisk: String?`, `approvalReason: String?`, `expiresAt: Date?`, `goalObjective: String?`, `goalCriterion: String?`, `detailJSON: String?`。
   - `RemoteFormField` / `RemoteFormOption` 扩展：`descriptionText: String?`（选项说明）, `otherLabel: String?`, `otherDescription: String?`, `bodyMarkdown: String?`；`RemoteFormRequest` 扩展 `questionBodies: [String: String]?` 或在 field 上加 `promptBody: String?`；`required` 在 Kimi 默认填 `true` 并提供「跳过此题」发 `skipped`。
   - `RemoteContextUsage` 增加 `maxTokens: Int? = nil` 与 `modelID` 正确关联（修 `contextLimit` `nil == nil` 匹配 `models[0]` 的 bug：`contextLimit` 先取 `usage.maxTokens`，再非 nil 匹配 modelID，最后取当前会话模型 `max_context_size`）。
   - `RemoteError` 保持现有 struct 增加 `detailsJSON: String? = nil` 与 `endpointUnavailable` 严格判定兼容（Kimi 桥把 `KimiError` 的 `code/statusCode/details` 映射过来；`statusCode` 用按 code 段推导的语义 HTTP 码而非全是 200）。`RemotePromptStatus` 增加 `case cancelled`（或处理 `.aborted` 为不标 sent 并移除 outbox + 撤回文案——加 `cancelled` case 需检查 switch 穷举处，或复用现有失败/停止文案避免大范围 switch 修改，由桥接/store 特判 `aborted` 返回 `nil` 或专用 status）。实施时以最小编译改动为准，**优先给现有枚举的 switch 补 default 或就地复用 case**。
2. `RemoteEvent` 新增 case（`RemoteEvent` 不是 `Codable`，只是内存 `enum`）：
   - `.inboxReplaced(sessionID: String, items: [RemoteInboxItem])`（queue 帧驱动）
   - `.todoUpdated(sessionID: String, agentID: String, items: [KimiTodoItem])`
   - `.goalUpdated(sessionID: String, goal: KimiGoal?)`
   - `.sessionProfileUpdated(sessionID: String, model: String?, thinking: String?, permissionMode: String?, planMode: Bool?, compacting: Bool?, compactionPendingPromptID: String?, swarmMode: Bool?, towerMode: Bool?, missingModel: String?, profileRevision: Int?, status: String?)`（或复用并扩展 `.agentState`，但新增独立 case 不破坏现有 `RemoteEventTests` 构造器）
   - `.turnRetryUpdated(sessionID: String, message: String?)`（nil 清除）
   - `.notice(sessionID: String, level: String, title: String, detail: String?, code: String?)`
   - `.turnOutcome(sessionID: String, outcome: String, endReason: String?, errorMessage: String?, continuation: String?, kind: String)`
   - `.turnsRemoved(sessionID: String, turnIDs: [String])`
   - `.itemsRemoved(sessionID: String, itemIDs: [String])`
   - `.interactionsChanged(sessionID: String)`（本地已按帧 upsert/remove 后的轻量通知，store 定向刷新 pending 而非全量 refresh）
   - `.agentEnded(sessionID: String, agentID: String)`（btw/子代理关闭）
   - `.backgroundActivityChanged(sessionID: String, hasBackground: Bool)`
   `RemoteMonitorStore.handle` switch 处理这些 case（Kimi 分支专属逻辑；OpenCode 不发出它们）。`mergeMessages` 去掉 `trailing` 幽灵保留（或仅在 outbox 有未确认项时由 `applyOutboxToMessages` 保证乐观项仍在）；`touch` 改用带 pin 的 `sessionOrder(pinned:)`；`refresh` 增加防抖/合并与 baseline 保护（拉取期间到达的 WS 变更不被旧 HTTP 快照覆盖）；`.tasks` 更新不再被单帧覆盖（由 KimiBridge 保证发出的 `.tasks` 永远是聚合后的全量列表，同时 KimiLive 与 bridge 只维护一份 task 状态源）；`expiredInteraction` 修正为只认 `[40902,40404,41001,41002]` 或 `code == nil && (statusCode == 409 || statusCode == 410)`；`cancelInbox` 遇 `code == 40402` 本地删项并静默刷新；outbox 弱网对账失败（`nil` 返回）**保持 `.pending` 继续调度重试直到预算耗尽**（`reconcileIfDelivered` 未确认不能返回 `true` 当终态！区分「已确认送达」「对账读取失败但未确认」「确认未送达」三态），`kimiHasPrompt` 不要全量翻页所有历史 turns（只查 `GET /prompts` active/queued 与最新一页 `turns` 的 `prompt_ids`，减少几十倍请求）；`PUT` 前持久化完整快照，网络/超时/5xx 直接对原路由原 body 做持久化预算内退避重试（与幂等账本一致；route 改变时不可混用 PUT/POST 同 body 重发——账本 fingerprint 含 route！）。

---

## 7. 本地 Chat 改进设计（轨道 C，独立于 KimiKit 包）

全部在 Feral 主工程本地 Chat 模块（不依赖 `KimiKit`），SwiftData 新表/字段须向后兼容并注册进 `FeralSchema.models`：

1. **滚动上下文压缩 + 历史修复**（替换 `maxTurns = 6` 硬切失忆）：
   - 现状 `recentTurns` 只取 `.suffix(6)` 条消息（约 3 轮）、丢历史图片与附件文本（纯图用户消息 content 为空字符串）、`finishPartial` 把 `（已停止）` 拼进落库 content 喂回模型。
   - 新增 SwiftData `@Model ChatContextSummary`（`conversationID: UUID` 唯一索引、`summaryText: String`、`summarizedThroughDate: Date`、`tokensBefore: Int`、`tokensAfter: Int`、`updatedAt: Date`），注册进 `FeralSchema.models`；`ChatModel` 增加 `contextLimit: Int?`（从 `ChatModelsDev` 的 `limit.context` 解析写入，静态表给合理默认，Codable 可选向后兼容）。
   - 预算与触发：估算 token（保守 `max(中文字符*0.9, 字符数/2)` 简化公式，取保守偏大）达到 `contextLimit * 0.78` 或 `used + 输出预留(12k) >= contextLimit` 时先压缩再发；无 `contextLimit` 时用保守默认阈值（如 48k tokens）保证长对话不失忆不硬切。溢出兜底：捕获错误消息含 `context length`/`context window`/`maximum context`/`too many tokens` 或 HTTP 413 → 强制压缩一次并重发（最多 2 次）。
   - 摘要 prompt 改编自 Kimi `compaction-instruction.md`（无 shell 版）：给接手模型写接棒摘要而非读后感；用对话语言；五段核心（最新诉求与意图/已定决策与约束 vs 未决问题/高保真事实与关键数字与来源 URL/尚不知道的缺口/后续计划与已定细节）+ 诚实标注未验证、长度成正比、不调用工具、支持用户自定义侧重。
   - 组装：`[system] + [首条用户消息原文(超长保头截断)] + [user 角色接棒摘要(带 Kimi 接棒前缀改编，不提 grep 本地文件)] + [摘要之后未覆盖的近期完整消息]`；近期消息按 token 预算从尾往头装（不再硬切 6 条）；近 1–2 轮用户图片可重发，历史轮图片用占位文字标注；纯图消息绝不产生空 content；落库 content 不拼 `（已停止）`（UI 按消息状态单独显示灰色「已停止」标——给 `KimiChatMessage` 加可选 Bool 字段 `wasStopped` 或用 SwiftData 轻量可选字段，老库 nil 兼容）。
   - UI：会话内顶部/时间线显示可折叠「前情摘要」卡（点击展开看摘要全文，「查看压缩前原文」可展开被摘要覆盖的消息——原文仍在 SwiftData 不删！）；菜单加「整理上下文…」（可选填侧重）手动触发（生成中触发则排到本轮结束后执行，UI 显示「已预约整理上下文」）。
2. **Reminder 与防注入**：
   - 请求组装时临时插入 `<system-reminder>`（**不写入 SwiftData**，不出现在 UI/搜索/导出）：日期+时区锚点（放尾部当前 user 前，保 system 前缀缓存）、中断说明（上一轮被停止时）、模式提醒；防注入声明统一覆盖 `<search_results>`、`<page_contents>`、附件正文标签。
   - `AgentRunner.input` 保留多轮角色结构（或明确 XML 分隔，不裸拼中文前缀串成一条 user）；子代理 system 补当天日期与时区。
3. **链接正文抓取 `WebPageReader`**（零新外部依赖）：
   - 抓取流程：手动重定向（最多 5–8 跳，每跳校验）、总超时 20–25s、响应上限 8 MiB、`text/plain`/`text/markdown` 直传 passthrough。
   - **必须做真 SSRF 私网拦截**（Kimi 的 `local-fetch-url.ts` 源码里只校验了 protocol 没拦私网，文档宣称与实现不符！）：host 为 IP 字面量或经 `getaddrinfo` 解析出的 IPv4/IPv6 必须不在 `127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 0.0.0.0/8, ::1, fc00::/7, fe80::/10`；逐跳都查。
   - HTML → 正文：零依赖解析（用 `XMLParser` 容错预处理或手写小型 HTML 扫描器/用系统 `libxml2` 通过 C 函数——若 C 桥接麻烦，写纯 Swift 轻量 HTML tokenizer 剔除 `script/style/noscript/svg/nav/footer/header/aside` 块，按 `article`→`main`→最大 `<p>` 密度容器提取标题/段落/列表/代码块为纯文本 Markdown，成功率实测用常见文章 HTML fixture 保证）。单篇上限 12,000 字符（截断标注）。输出 `[FetchedPage]` 复用 `ChatStore.prompt` 现有 `pages:` 参数与 `<page_contents>` 注入通道！
   - 入口：用户文本含 `http(s)://` 链接（排除图片直链/纯域名代码误识别，复用 `LinkDetector`）时自动预读最多 2 个（与搜索意图判断并行，失败不阻塞发送），composer 上方显示「🔗 已读取链接正文」/「链接读取中…」胶囊；子代理工具加 `WebFetchTool`（含引用提示「请用 [title](url) 引用」与主文本/原文说明）。
4. **技能胶囊（Skills）**：
   - `@Model ChatSkill`（或 Codable 存 SwiftData 表）`id/name/emoji/title/descriptionText/bodyTemplate/argumentNamesJSON/builtIn/sortOrder`，注册 `FeralSchema`；首次启动 seed 内置技能（不存在才插入，用户改后不覆盖）。
   - 内置内容：改编 Kimi 官方 `write-goal` → **「把需求说清楚」**（终态/证据/边界/循环/停止规则五要素 + 先草稿确认）、改编 `review-pr` → **「代码/方案审查」**（前后行为回归不变判据、默认翻转/分支顺序/老数据兼容、严重度分级、有证据才报不报 lint 风格）、改编 `translate-docs` → **「技术翻译/润色」**（命令参数路径不译、保留限定词、术语一致）；再自建 6 个高频纯文本模板（「深度调研提纲」「长文/论文精读」「代码解释」「SQL/正则生成」「文案润色」「头脑风暴」）。
   - 参数展开 Swift 实现（`$ARGUMENTS`、`$0`/`$1` 引号分词、命名参数、无占位自动追加 `\n\nARGUMENTS: ...`、参数 XML 转义）；用户侧气泡显示原文 + 技能 emoji/名称小角标，发给模型 `<skill-loaded name="...">正文</skill-loaded>` 包裹模板 + 用户输入。
   - UI：放在 `Feral/Features/Chat/` 内的技能胶囊横条/选择 sheet 与管理页（增删改、启停、编辑 body/参数提示），入口放 `ChatView` 上方或 `ConversationListView` 菜单（**不改 `SettingSheet.swift`**）。选中后若带参数提示则显示轻量参数输入框或直接接着打字作为 `$ARGUMENTS`。
5. **搜索/工具去重刹车**：在 `ToolRegistry.use` 中间件里做：同规范化 query 缓存结果不重复打搜索网关；连续相同 key 第 2 次提醒（先说明期望新信息）、第 3–4 次强烈收束（对应手机 4–6 步预算，阈值比桌面 3/5/8 小）。
6. **子代理增强**：
   - 子代理 thinking 档固定用轻量档（`low` 或 `lightRequestOptions`，不跟随主模型 `max` 烧钱），主代理汇总保持用户档位；`parentTools` 也注册 `web_search`（简单事实主代理直接搜一次，复杂多主题才 spawn，写进 `parentInstruction`）。
   - 委派 prompt 升级：自包含简报（目标+已知信息+交接细节）、调研给问题不给死步骤、不外包理解、不重复子代理已做的搜索、子代理结果用户看不到必须由主代理整合并附 URL；子代理输出四段简报（核心结论/关键数据/真实来源 URL/未证实点）。
   - 并发与流式：`LocalSpawnAgentTool` 支持单次委派 `tasks`（1–3 个，向后兼容单任务调用）内部 `withTaskGroup` 最多 3 并发跑独立子 loop，搜索限流时退避；主 loop 设置 `onStream` 将最终回复 textDelta 接入 `ChatStore` 的 `StreamTextBuffer` 流式渲染（解决子代理模式最后一次性砸全文）；子代理停止时保留已收集简报；`SubAgentRun` 快照正常持久化。
7. **自动语义标题 + Markdown 导出 + 列表分页**：
   - 首答成功落库后异步生成（输入 user 截 400 + assistant 截 300，`lightRequestOptions`），清洗去引号/首行/截 40 字；**绝不覆盖手动改名**（单独 `generatedTitles` 存储，与手动 `titles` 分开），设置或会话菜单可「重新生成标题」。
   - `ConversationActionMenu` 加「导出 Markdown」（含 frontmatter、正文、可选折叠思考，过滤 failure 行）用系统分享面板/ShareLink 分享 `.md`，加「复制为 Markdown」；`ConversationLog.summaries` 默认 limit 50 调大到 500（或分页加载更多）。
8. **本地旁路轻问（可选加分，时间允许做）与追问 chips**：
   - 追问建议 chips（P2）：回答完成后 `lightRequestOptions` 生成 1–3 个 ≤20 字追问（借鉴 `PROMPT_PREDICTION_INSTRUCTION` NEVER 规则：不客套、不反问腔、报错/敏感话题沉默），横向胶囊显示在输入框上方，**点击填入草稿不自动发送**；绑定 generation 与消息 id 防竞态，开始输入/新轮/切会话即取消清空；默认开启可关（存 UserDefaults）。
   - 本地旁路轻问 sheet（P2）：临时 `[LlmMessage]` 数组以当前会话近期上下文/滚动摘要为底，问完关闭不污染主会话历史，提供「把结论带入主对话草稿」按钮。

---

## 8. 测试与验收策略

- **包测试**：`swift test --package-path Packages/KimiKit`（macOS 原生，秒级）——覆盖 wire 解码（含 2.7/2.10.2/2.11 差异 JSON）、错误码映射、版本/能力门、Auth 刷新合并与轮换、Envelope `data:null` 非 0 code、Reducer 全部帧语义与合并边界（undo、turns.removed、item.removed、queue 替换与 `canceled_prompt_ids`、task 单帧 upsert 不抹其他任务、interaction ended 本地精准消失与子代理 `agent_id` 归属、context `max_context_tokens`、profile_revision 重置）、Transcript 映射（origin 各分支、空失败轮、compaction 成败、notification 预览、Write content/Edit 真 diff、NotifyUser、Skill、TodoList、PlanReview）、LCS diff、Shell 危险命令、审批/Plan/Goal/提问 body 精确 JSON、prompt content 块（图片 `file_id` 走 `image` 块！）、`aborted` 回执、LiveClient 看门狗/重连全量重订/订阅失败退避与永久码区分/task.watch 偏移续传、URL 单冒号（`/fs:browse`、`/fs:mkdir`、`prompts:steer`、`sessions:import` 等）精确断言。
- **主工程测试**：`xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,id=<我们的专用模拟器UDID>' -derivedDataPath .build/DerivedData -only-testing:FeralTests`。
  - 迁移 Kimi 纯协议测试到 `Packages/KimiKit/Tests/KimiKitTests`（适配新 API，断言不缩水），`FeralTests` 保留并更新桥接与 store/UI 集成测试；新增 `KimiFeatureAPI` fake 驱动 `RemoteMonitorStore` 新状态（todo/goal/plan/retry/compact/queue/undo/interaction 归属等）测试。
  - 本地 Chat 新增 `FeralTests/LocalChat*Tests.swift`（压缩预算与摘要接棒、历史修复、SSRF 私网拦截、HTML 提取、技能参数展开、去重刹车、标题不覆盖手改、Markdown 导出过滤等）。
  - 迁移/删除 `FeralTests` 文件时注意 `project.yml` `FeralTests` 是目录引用（`path: FeralTests`），`Makefile generate` 的 manifest 会检测文件列表变化触发 `xcodegen generate`；包内新增 `.swift` 文件 SPM 自动收录无需改 `project.yml`。
- **环境约定**：
  - 专用模拟器 UDID：
    - 轨道 K / 最终全量：`Feral-KimiKit-Test` = `D8846BAE-EB58-49A9-8449-FB90D6B83602`（主 checkout 用 `-derivedDataPath .build/DerivedData`）。
    - 轨道 C（local Chat worktree 内）：`Feral-LocalChat-Test` = `F4BFA375-DDF0-406A-A88E-85F3842CF40F`（worktree 内用各自 `-derivedDataPath .build/DerivedDataLC`）。
  - 所有 git commit 由主控统一执行（worktree 内的轨道 C 在自己分支上自行 commit 也可以，因为独立 worktree 有独立 index；主线 checkout 的 git 操作只由主控做）。
  - **绝不执行 `git push`**，不执行 `git reset --hard`、不 `git checkout --` 覆盖他人改动、不读 `~/.kimi-code/credentials`、不启动占用端口的 `kimi` 服务。

---

## 9. 第四路（官方 Web/Desktop UI 与源码逐项核对）补充契约（与前文冲突时以此节精确源码核实为准）

### 9.1 立即修的新增线上 Bug（并入 K8/K9 第一波）
- **Stop 空等 20s**：`POST /sessions/{id}:cancel` 返回 `data: {cancelled: Bool}`（`code:0`）。会话已空闲/目标 agent 不存在/未激活时返回 `cancelled:false`。`KimiBridgeClient.interrupt` 必须解 `{cancelled: Bool}` 返回 Bool（或新接口 `stopSession` 返回 `Bool`）。`stop()` 收到 `false` **立即 `finishStop` 结束停止态**并刷新一次状态，**不启动 20s 超时 timer**；只有 `cancelled == true` 才启动超时 timer。官方 Stop 优先级：① worktree setup 为 `running` 时调 `POST .../worktree:cancel`（普通 `:cancel` 停不掉 git setup）；② 明确目标 `prompt_id` 用 `:abort`（`40402` 幂等）；③ main busy 时 `:cancel`（菜单另给「同时停止后台任务」`include_background: true`）。`include_background` 不加默认导致后台 shell 在 `:cancel` 后仍跑——主会话「全部停止」选项传 `true`。
- **远程 Markdown 性能与安全（T10a）**：`RemoteTranscriptView` 每次渲染都重新 `MarkdownContent(...)` 正则+解析且无缓存，且没挂 `.markdownImageProvider`/`.markdownInlineImageProvider` 导致 `TapToLoadImageProvider` 未生效、正文块级图片自动联网加载（违背 README 承诺）。修复：加按消息 id + sourceText 相等的解析 LRU 缓存（本地与远程共用），挂上已有的 `TapToLoadImageProvider` / `PlaceholderInlineImageProvider`。
- **`activeSessionIDs` 双拉全量**：`connect`/`refresh` 同时拉 `sessions` 和 `activeSessionIDs`，而 Kimi `activeSessionIDs` 内部又拉一遍全量分页列表。改为从已拉取的 `sessions` 的 `activity` 字段一次派生（或单独请求 `GET /sessions?activity=turn&fields=id,archived&page_size=100` 轻量投影）。`fields=id,archived` 投影时 `page_size` 上限 **10000**（普通完整对象上限 100）。`page_token`/`page`/`before_id`/`after_id` 互斥；过滤条件变了旧 `page_token` 报 **`40922 PAGE_TOKEN_MISMATCH`**，遇 `40922` 清 token 从第一页重拉。
- **会话目录与全局 `session` 帧**：全局 `session` 帧只做列表行字段合并（`title`/`activity`/`updatedAt`/`pendingInteraction`/`cwd`/`worktree`/`lastTurnOutcome`），**不因为全局帧 `activity != "turn"` 就对非选中会话或元数据更新发 `.executionEnded` 并全量 `refresh()`**；当前选中会话执行态由 WS `turn.started/turn.ended`（结合 `continuation`/`kind`）与 `agent` 帧 `status` 驱动；`activity == "background"` 表示后台任务还在跑（busy），主轮是否活跃看 `activity == "turn"`。

### 9.2 Slash 与 Mention 菜单精确规则
- **Web 内置斜杠命令是客户端 11 个常量**（不是 TUI 50 条表）：`/new`、`/plan`、`/swarm`、`/tower`（仅 `meta.experimental_flags["tower"] == true`）、`/goal`、`/btw`、`/compact`、`/undo`、`/fork`、`/reload`、`/export`，外加 `/feedback`。
  - 映射表：`/new` → `POST /sessions`；`/plan`（支持本地解析 `on|off`）→ `/profile plan_mode`；`/swarm` → `/profile swarm_mode`；`/tower` → `/profile tower_mode`（`40935` 提示未开实验 flag 或互斥）；`/goal pause|resume|cancel` → `goal_control`，`/goal <正文>` → 两步 Goal 创建（见 §9.4）；`/compact [指令]` → `:compact`；`/undo` → 弹确认后 `:undo`（取最近可撤 opener 的 `turn_id` 或让用户在消息菜单选）；`/fork` → `:fork`；`/reload` → `:reload`（`40901` 提示「会话忙碌时无法重新加载」）；`/export` → 分享 Markdown（或明示的诊断包 ZIP）。
  - Skill 命名：`source == "builtin"` 显示 `/{name}`，其它来源显示 **`/skill:{name}`**；匹配同时兼容裸 `/{name}`（大小写不敏感）。选中 skill 条目插入 skill pill/草稿 chip 让用户继续写参数（不立即执行）；`acceptsInput` 内置命令补成 `/compact ` 留光标；无参内置命令直接执行。
  - 触发规则：行首（非 inline）支持 `/` 和 **`、`（中文顿号）** 触发（`、`**只在文本最开头且该词后无其它非空白内容**时允许，避免中文句子里打顿号误弹菜单）；inline（句中）只支持 `/` 且**只列 skills**。menu 内模糊匹配 name/description。
- **`@` 补全规则**：支持半角 `@` 和全角 `＠`，允许紧跟中文触发；`foo@bar`（ASCII 单词中间）不触发。文件搜索用 `POST /api/v1/workspace/fs:suggest`（`workspace` 传 `workspace_id` 或绝对 `cwd` 均可）body `{workspace, query, limit:20, follow_gitignore:true, stream:false}`（`fs:search` **没有 `show_hidden` 也没有 `stream` 参数**）。防抖 **70ms**、取消旧 Task + 递增序号防迟到乱序。**空 `@`（query 为空）不显示 skills**，非空 query 才混排 skills；skill 排序 project > user/extra > plugin > builtin。用户若被 `fs:suggest` 404 则回退 `fs:search`。
  - **消除双份文件引用**：Feral 目前选服务器文件既往正文加 `@<absPath>` 又发 `type:'file'` 块（模型看到两次路径）。统一：正文 token 显示 `@文件名` 或文件 chip，发送时只带一次 `type:'file'`/`image` path 块（或在 `metadata` 记录 chip，正文保留可读名但不再重复塞 `type:'file'` 提示），实现时保证模型只收到一次文件内容/路径提示。
  - **Skills 过滤与 `skills` 字段铁律**：
    - 列表过滤：`scopes == nil || scopes.contains("web")` **且** `type == nil || ["prompt", "inline", "flow"].contains(type)`（其它 type `:activate` 会报 `40912`）。
    - `skills` 数组方式调 `PUT /prompts/{id}`：服务端 `promptWithSkills` **要求 `content` 非空且 `skills` 非空**——所以走 `skills` 数组时 `content` **必须至少含一个非空 `text` 块**（放用户参数或 `"/skill名"` 简短文本）；纯无参单 skill 优先用 `:activate`（body 支持 `args`、`attachments`、`prompt_id`，`name` 需 URL path encode）。

### 9.3 Thinking、权限模式与 Plan 的精确细节
- `thinking` 在 `/profile` 里是**纯字符串**（`'off'` 或 effort 名），不是 `{enabled, effort}` 对象（对象那是全局 `/config` 的格式）。
- 档位计算（`modelThinking.ts`）：`capabilities` 含 `always_thinking` → 不给 `off`（档位 `support_efforts`）；含 `thinking` → 给 `["off"] + support_efforts`；都不含 → 不开放（UI 不显示思考切换）。默认档取 `default_effort` ?? `support_efforts[中位数]`。绝不发 `'on'`。切模型/思考档缓存提示文案：「切换模型或思考程度会使已有的提示词缓存失效，建议新建会话以避免额外 token 消耗。」
- 权限模式官方中文标签与描述（直接硬编码，无需 i18n 框架）：
  - `manual`：**「始终询问」** — 「仅自动读取，其余操作逐一向你确认」
  - `yolo`：**「必要时询问」** — 「自动完成常规修改和命令；高危操作、提问和计划仍会问你」
  - `auto`：**「完全自动」** — 「所有操作和判断自动完成；只有计划模式下的计划仍会等你审阅」（**比 yolo 激进得多**：敏感文件、危险命令拦截、Agent 提问都不再问你！切 `auto` 必须强确认弹窗；切 `yolo` 也附提示）。
- 受管策略可能回落权限模式/模型：切换后以响应 `agent` 或 WS `agent` 帧为准；`GET /sessions/{id}/warnings` 返回 `{warnings:[{code:'agents-md-oversized'|'managed-policy-fallback', message, severity}]}` 可显示黄色提示条（打开会话时后台 `try?` 拉一次，不阻塞）。
- 模型列表能力标签（C10）：`capabilities` 含 `image_in` →「图片理解」，含 `always_thinking` →「始终思考」，含 `thinking` →「思考」，`max_context_size` 格式化如 `256K 上下文`。模型选择面板加本地搜索框与「最近使用」3 个胶囊（记录最近 20 个 alias，可同步 `ui-preferences` 的 `models.recent_ids`）。

### 9.4 Goal、Plan 审批与 `goal_start` 修正
- **Plan 审批按钮（对齐官方 `ApprovalCard.vue`）**：底部三个动作——「修改」（展开输入框，提交 `{kind:"approval", decision:"rejected", selected_label:"Revise", feedback: fb非空 ? fb : nil}`）、「拒绝并退出」（`decision:"rejected", selected_label:"Reject and Exit"`，醒目样式）、有 `options` 时把每个 option 做成正文区方案按钮（点哪个传哪个 `selected_label: option.label` + `approved`），无 `options` 时显示主按钮「批准 plan」（`approved`）。**绝不显示「始终允许 / 本会话内批准」**（`reviewable: 'never'`）。标题「按这份 plan 开始实现?」。
- **`goal_start` 审批卡**（`display.kind == "goal_start"`，`completionCriterion` 是 **camelCase**）：`reviewable: 'never'`，**也隐藏「始终允许」**！显示「启动目标?」+ objective + 「完成条件：\(criterion)」；按钮提供：「按当前权限批准」（`approved` 无 label）、「以 必要时询问 开始」（`approved, selected_label:"yolo"`）、「以 完全自动 开始」（`approved, selected_label:"auto"`）、「拒绝」（`rejected`）+ 可选 feedback。不要传 `scope:"session"`。
- **Goal 创建是两步**（`useGoalActions.ts`）：
  1. `POST .../profile` `{agent_config: {goal_objective: objective, plan_mode: false, tower_mode: false}}` 建立 goal 状态；
  2. 紧接着 `PUT .../prompts/{prompt_id}` 发送任务文本作为 prompt 启动第一轮执行（只写 goal_objective 不开跑！）。
- Goal 精确中文错误文案（按 `code` 判断）：
  - `40913`「当前会话已有一个进行中的目标，请先取消它再创建新目标。」
  - `40914`「没有找到可操作的目标，可能它已经结束或被取消。」
  - `40915`「当前目标状态不支持这个操作。」
  - `40916`「这个目标无法恢复（可能已取消或已完成）。」
  - `40917`「目标描述不能为空。」
  - `40918`「目标描述太长了，请精简后重试。」（上限 4000 字）
  - 取消目标确认文案：「是否需要取消当前目标？取消后将无法恢复，同时会停止当前正在执行的目标轮次。」
  - `goal` 帧没有 budget 字段，只展示 `turns_used`、`tokens_used`（已用 output token）、`wall_clock_ms`（格式化时长）、`status`（`进行中 / 已暂停 / 已阻塞 / 已完成`）。

### 9.5 `file-history`、Git、Diff、Undo、Fork 精确边界
- **`file-history` 只保留最近 5 个已完成轮次 checkpoint**（`FILE_HISTORY_TURN_WINDOW = 5`）！更早的轮再调 `changes` 会返回 `{changes:[], recorded:false}`。
  - 参数必须是 **`turn_number`**（`turn.turn_number`，query string 可传数字），传 `turn_id` 报 `40001`。
  - 客户端做 **settled 缓存**（内存每会话保留最近 ~50 轮结果；`recorded == false` **不缓存**为 settled 或标记可从工具兜底，以便活轮刚结束能重拉到；已拉到的 settled 结果长期保留，服务端淘汰 5 轮后仍能展示）。只对**最近 3 个已结束轮**自动预拉（并发闸限制 ≤2 的后台读取），其余点击时再拉。
  - 请求 `/file-history/content?turn_number=<n>&path=<p>&phase=start|end` 判读：`data.content == null` → 快照不可用（不是空文件！）；`data.content` 非 null 但 `content` 字符串为 nil 且 `binary != true` → **该阶段文件不存在**，diff 时当 `""`；`binary == true` → 显示「二进制文件已修改」不跑 diff；`oversize == true`（>4 MiB）不内联 diff。
  - **老轮（`recorded == false`）兜底**：直接从已加载 `turn.items` 里收集成功的 `file_io` 且 `operation ∈ {edit, write}` 的 `display`，按 `path` 分组：`start` 取第一次 `before`（无则 `""`），`end` 取最后一次（`write` 取 `content`，`edit` 取 `after`），用 `KimiDiff` 算 LCS diff，UI 小字标注「基于编辑工具记录（Shell 修改不含在内）」。
  - `file-history` 只捕 Edit/Write 工具（不含 Bash/脚本改的文件）；子代理编辑计入 main 当前轮；正在运行的最后一轮也支持查 `changes`。
- **`fs:git_status` / `fs:diff`**：`fs:diff` 服务端直接执行 `git diff-index -M -p --no-color HEAD`（未跟踪文件用 `git diff --no-index /dev/null`）返回**标准 unified diff 字符串**（带 `---`/`+++`/`@@` 头）——写 `KimiDiff.parseUnified(_:)` 直接解析 hunk 和行号，不用重新 LCS！非 git 目录报 `40908` → 显示「当前目录不是 Git 仓库」空态。
- **会话列表 `include=git`**：`GET /sessions` query `include=git` 可让 session 带 `git: {branch?, pull_request?:{number, state, url}}`（服务端有 60s 缓存）。打开 `include=git` 若感觉列表变慢就只在前 1–2 页用或改按需 `fs:git_status`（默认列表请求可加 `include=git` 让项目分组行/会话行显示分支小标签，实测注意列表体积）。
- **Diff 算法预算（官方 `diffLines.ts`）**：LCS 前先裁掉公共前缀和后缀行，仅对中段跑 LCS，限制 `(m+1)*(n+1) <= 1_000_000` 单元格；超预算退化为前 500 行 del + 后 500 行 add + 省略标记（避免卡死）。单文件 >1 MiB 字符不内联 diff 给提示。
- **Undo 细节**：`40911` 的原因在**错误信封的 `data` 里**（`{reason:"empty"|"compaction_boundary"|"insufficient", requested_count, undoable_count}`），不在 `details`——`KimiError` 与 HTTP envelope 解码器**必须同时保留错误信封的 `data`（原始 JSON Data/JSONValue）和 `details`**！`40911` 时读 `data.reason` 给准确文案。官方确认弹窗文案：「撤销后，这条消息及之后的会话内容会从上下文中移除，这条消息的原文会放回输入框；已修改的文件和代码不受影响。」撤销成功后原文填入草稿（草稿非空用 `typeBelow` 追加下方，不覆盖）。给消息加 `.contextMenu` 前先把 `sourceTurnID`（`turn.turn_id`）存到 `RemoteMessage` 扩展字段。
- **Fork `turn_index`**：官方传的就是 **`turn.turn_number`**（数值引擎 turnId，`conversationToTurns.ts:266` `forkTurnIndex: last?.turn_number`），**包含该轮**（保留到该轮结束）。所以「从此轮分叉」传 `turn_index = turn.turn_number`（nil 时省略退化为整会话 fork）！fork 返回的 `data` **直接是 session 对象**（不是 `{session:...}` 包装）。fork 成功后直接打开新会话。worktree setup running 或 compaction 进行中不可 fork（报对应错误码给提示）。
- **详情页 `moreMenu` 与导出**：
  - Kimi 详情页补菜单项：重命名、智能生成标题（`/title/generate {force:true, source:"digest"}`，`40923` 轻提示）、Fork 当前会话（成功后 toast/直接打开新会话）、归档/取消归档、分享 Markdown、导出诊断包（`.zip`）、重新加载会话（`:reload`，archived 禁用）。
  - Kimi 的「导出」从用户视角改名/修正：列表分享 `.md` 走本地拼 Markdown（分页拉取最多 10 页或提示范围）；若保留 `/export` 入口，命名清晰为「导出诊断包 (.zip)」，必须检查 `Content-Type` 含 `application/zip` 且前 4 字节 `50 4B 03 04` 才算成功；若 `Content-Type` 含 `json`（HTTP 200 错误信封！）解析 `code != 0` 抛错显示 `msg`；文件名用清洗后的标题 + 短 id 加 `.zip`（不要用 UUID `.md`）。

### 9.6 队列高级操作、草稿、Prompt 历史、长粘贴折叠
- **队列 `:move` 规则与串行化**：`before_prompt_id` 移到队尾时**省略该字段**（不要传 null/空串）；必须是当前队列里另一个排队项 ID（不能是 active prompt ID）；目标不在队列报 `40402`。**`:move` 请求必须按会话串成 Task/Promise 链依次发送**，乐观更新本地顺序，失败回滚到最近一次确认的 `queue` 帧顺序。排序操作放每行 `Menu`（「上移 / 下移 / 移到队尾」），不用拖拽手势（避免滚动手势冲突）。
- **队列编辑与插话**：
  - 「编辑」队列项 = 先备份内容 → 调队列 `:abort` 撤回 → 成功后按 `typeBelow` 放回草稿（若草稿非空追加下方不覆盖）。
  - 一键「插话」按钮高亮放在**队首（`qi == 0`）**（非 worktree hold 时），其余项在菜单里也可提供「插话执行」（或只给队首，以队首为主按钮最稳）。`prompts:steer` 的 `40402` 视为已消费静默刷新。
  - Composer 运行中常驻「插话 | 排队」窄分段选择器（替代每次发送多点菜单），默认 `'steer'`，本地持久化并可选同步 `ui-preferences` 的 `composer.running_send_mode`（值 `'steer'|'queue'`）。
- **按会话持久化草稿**：在 Feral `RemoteMonitorStore` 或独立 `RemoteDraftStore` 按 `serverID + scopeKey`（已建会话 `session:<sid>`，新建未发会话用 `project:<projectID 或 cwd>`——比官方 `__new__` 跨项目共用更好）保存文本 + 已上传完成的附件元数据（仅 `fileID != nil` 的项可跨重启恢复；图片本地副本存草稿目录）到 Application Support JSON（防抖 300ms 写盘）。切会话先存旧再载新，**归档不清草稿、删除会话才清**。发送失败恢复遵守 `typeBelow` 不覆盖原则。
- **Prompt 历史按钮**：本地存磁盘 JSON，每 `serverID` 最近 **100 条 / 2 MB** 上限、相邻去重；每条带 `sessionID/title/时间`；历史 sheet 支持「本会话 / 全部会话」切换与搜索，点某条「填入输入框」用 `typeBelow` 填入**绝不自动发送**；首次也可从已加载 turns 的 `origin.kind == "user"` 用户消息做种子。入口放 `+` 菜单和全屏编辑器。
- **长文本粘贴折叠卡（Paste Pill）**：拦截纯文本粘贴（CRLF 归一 LF），**≥2000 字符或 ≥40 行**时折叠成草稿 pill（`📄 首行摘要… · N 行`），点击弹编辑 sheet（等宽 TextEditor、查看/编辑、复制、清空保存即删除、放弃确认）。发送时**把 pill 展开回完整纯文本放进 text content 发送**（不转成附件），并在 prompt `metadata` 里带自定义键 `"feral_paste_spans"` 或轻量分段记录，使历史用户气泡能识别并把超长段默认折叠为 10 行内摘要 +「查看粘贴全文」。若总长逼近 8 MiB（或 `<2.10.2` 逼近 1 MiB）提前提示可改发 `.txt` 文件附件。

### 9.7 会话列表本地未读、状态徽标、MCP/插件/工具开关、赞踩反馈
- **会话行状态优先级**：`approval 待审批 > question 待回答 > running 运行中(turn) / 后台(background) > failed(last_turn_outcome == "failed") > unread 未读 > idle`。
  - `RemoteSession` 增加可选字段 `activity: String?`、`pendingInteraction: String?`、`lastTurnOutcome: String?`、`lastPrompt: String?`（Codable 用 `decodeIfPresent` 保持磁盘缓存旧 JSON 兼容），映射填充。
  - 列表副标题显示 `lastPrompt`（`lineLimit(1)`）区分一堆同名会话；徽标区分「待审批」（橙）、「待回答」（蓝）、运行 spinner、「后台」小标、失败红叹号，不再全混一个橙点。
- **Kimi 本地未读（不冒充服务端回执）**：新增 `RemoteCapabilities.localUnread`（OpenCode 用原 `readReceipts`，Kimi `localUnread = true`）；Kimi 本地按 `serverID` 持久化 `viewedAtMillis: [sessionID: Int64]` 与 `manualUnreadIDs: Set<String>`；`idleMilliseconds` 填 `Int64(updatedAt*1000)`，`viewedMilliseconds` 读本地 `viewedAtMillis`（在 `manualUnreadIDs` 里则视为 0）；打开会话且前台可见时写 `viewedAtMillis[sid] = now` 并移除 manualUnread。长按菜单加「标为未读 / 标为已读」。`readReceipts` 仍为 false，不把本地未读说成跨端同步。
- **MCP 配置开关（翻案，但文案说明）**：`GET /api/v1/mcp/entries` + `POST /api/v1/mcp/entries:set-enabled`（body `{target: {scope:"global"} 或 {scope:"project", project_id: wid}, name, enabled}`，2.10.1+ 版本门，老版本尝试 `/mcp/servers` PUT 或隐藏）。注意：① `plugin`/`managed` 来源不能单独开关（报 `40945` MCP_SERVER_READ_ONLY，提示「插件/托管 MCP 请在插件设置中开关」）；② 项目未信任报 `40946`（提供「信任此项目」按钮调 `POST /workspaces/{id}/trust`，安全确认文案说明允许加载项目 MCP/hooks）；③ 开关改的是配置，提示「已修改配置，执行重载或新开会话后生效」并提供一键 `:reload` 按钮。开启 Kimi `mcpToggle` 后文案不再误导；不承诺插件内单个 MCP server 可单独关。
  - 插件列表与整插件开关也存在（P2 小）：`GET /plugins`、`POST /plugins/{id}:enable` / `:disable`（返回 `{ok:true}`，改动后需 `:reload`/新会话生效；手机端不做插件安装下载以免 30s 超时）。Skills 管理开关 `POST /skills:set-enabled {path, enabled}` 只对 `source == "custom"` 且 `toggleable == true` 可用，放 P2 高级设置可选。
- **按会话禁用工具（P2 小，接口很薄可顺手做）**：`GET /api/v1/tools?session_id=`（**必须传 session_id**）→ `{tools:[{name, description, source:"builtin"|"skill"|"mcp", mcp_server_id?, active?}]}`（`input_schema` 恒 null 不要解成非空）；无独立即时 PUT，随下一条非空 prompt body `disabled_tools: [全部禁用工具名]` 提交（**整表替换持久集，下轮才生效，不影响当前轮**）。UI 维护「待生效 disabled 全集」，基于 `GET /tools` 当前 `active == false` 的集合应用用户增删，提示「更改将在下次发送消息时对后续轮次生效」，发送后重拉 `/tools` 对账，提供「放弃更改」。
- **回答赞踩反馈（用 `/feedback`，绝不用 `/rating`）**：Gate = `capabilities.feedback == true` 且 `/auth` 的 `managed_provider?.status == "authenticated"`。
  - 👍：`POST /feedback` body `{kind:"turn", session_id, turn_id:<字符串 turn.turn_id>, rating:"up", client:"web"}`（`reply_id` 有则传 assistant item_id）→ `data:{feedback_id: Int}`。再点取消 `PATCH /feedback/{id}` body `{kind:"cancel"}`。
  - 👎：先 POST 拿 `feedback_id`，再弹 sheet 选原因 chips（可先拉 `GET /client-configs/feedback_form` 取 `config.reply_reasons.negative` 的 `id` 和 `label.zh`，为 null 或失败用 6 条内置默认：`incorrect`「结果不正确或不完整」、`missed_instructions`「没有遵循我的指示」、`off_topic`「偏题或超出范围」、`lost_context`「丢失上下文」、`slow`「速度慢或卡住」、`other`「其他」）+ 选填说明（≤2000 字），提交 `PATCH /feedback/{id}` body `{kind:"details", reasons:[...], content:"..."}`（空 reasons/content 至少传一项非空才发 details）。本地记录 `turnID -> (rating, feedbackID)`（服务端无 GET 历史评价接口，如实本地记忆）。PATCH 若遇云端不放行 PATCH 的极端情况则保留首评可用。

### 9.8 设备安全红线、深链直达会话、多电脑切换与 Worktree 完整流程
- **设备管理红线**：
  - **永不调用** `POST /api/v1/oauth/logout`、`POST /api/v1/remote-control {enabled:false}`。
  - **绝不**对「当前正在连接的这台设备自身的 `device_id`」调用 `deactivate` 或 `DELETE /devices/{id}`——服务端会**先 `disable()` 关闭本机 RC 隧道**把你当前的连接直接断开！UI 上对当前连接设备禁用/隐藏移除与停用按钮，只开放「重命名别名」（`PATCH` `{alias}` 1–50 字，安全）。
  - 设备下拉快速切换 sheet：在 Computer 根页或会话页提供当前电脑胶囊（显示 alias + 在线点），点开列 `KimiDeviceClient` 在线设备（也可并用 KAP `GET /remote-control/devices` 校验），点击无刷新切换连接（切 store server 并保留缓存首屏）。
- **扫码深链直达会话**：`KimiQRParser` 解析 `/devices/<id>` 与 `/devices/<id>/sessions/<sid>` 两种（4 段时 `parts[3]` 经 `removingPercentEncoding` 作 `sessionID`，校验非空；`deviceID` 同理 percent-decode 后非空，且检查无 user/password/port/fragment）。配对状态机保留 `pendingSessionID`，连接成功后调 `session(server:id:)` 拉取该会话并 `select` 打开详情，消费一次后清空（40401 则轻提示停留在列表）。更新 `KimiRemoteQR` 兼容：`deviceID` + `sessionID: String?`（旧初始化器带默认参数保持调用不破）。
- **Worktree 精确契约补充**：
  - 分支查询 `GET /api/v1/workspaces/{wid}/git/branches` → `{is_repo: Bool, head_branch?, dirty: Bool, remotes:[String], branches:[{name, committed_at?, remote_ref?...}], worktree_unavailable_reason?: "not_git_repo"|"repo_subdirectory"|"invalid_git_metadata"|"empty_repo"|"git_unavailable"|"git_check_failed"}`。`worktree_unavailable_reason` 非空时禁用并显示原因（如 `repo_subdirectory` →「工作区根目录不是 Git 根目录，无法创建工作树」）。
  - `source_branch` **必须是已存在的本地分支名**（不能填新分支名，否则 40001）；**新分支名由服务端自动生成** `kimi/<MMDD>-<4hex>`（手机不让填新分支名）。
  - `include_local_changes: true` 仅在所选 `source_branch == head_branch` 且 `dirty == true` 时可开启（提示「带入本地未提交改动（不含暂存），原目录不受影响」）；`use_remote: true` 基于远端最新（无远端回退本地）。
  - `POST /sessions` 带 `worktree:{source_branch, include_local_changes?, use_remote?}` **立即返回** session（此时 `worktree.setup.status == "running"`，session 暂在原 root），setup 在后台跑并通过全局 WS `session` `change == "updated"` 推送最新 `session`（含 `worktree` 和更新后的 `cwd`）。全局 `session` 更新必须把 `worktree` 与 `cwd` 都更新到列表/选中会话。
  - `worktree.held_prompt` 非空：UI 显示「消息已挂起，等待工作树就绪后自动执行」；若 `held_prompt.failure != nil` 显示失败原因与「撤回并重发」（调 `/prompts/{prompt_id}:abort` 撤 held prompt，原文放回草稿）。服务端已返回 `status:"queued"` / `accepted_as:"queue"` 的 prompt **不能**再被 Outbox 当作发送失败去重试（确保 `wasAborted` 与 `accepted_as == "queue"` 都视为已受理从 Outbox 清除，只是 UI 气泡保持排队态直到 turn 出现）。
  - `worktree:retry` body `{include_local_changes?, use_remote?}` 快捷按钮：「基于本地重试」（`{use_remote:false}`）与「基于远端重试」（`{use_remote:true, include_local_changes:false}`）；`worktree:use_local`（放弃 worktree 回原目录）、`worktree:cancel`（终止 setup）、`worktree:recreate`（`worktree.missing == true` 目录丢失时重建）。
  - 删除带 worktree 的会话：`POST /api/v1/worktrees:inspect` body `{paths:[path]}` → `{items:[{path, branch?, uncommitted_files, unpushed_commits, sessions:[{id,title,archived,busy}]}], errors}` 做风险预检 → 确认弹窗显示未提交/未推送风险（非 0 红字），开关「同时删除本地分支」（默认关，有其他会话在使用时禁用）；`POST /sessions/{id}:delete` body `{remove_worktree: Bool, delete_branch: Bool}` → `data` 含 `{deleted, worktree?: {outcome: "removed"|"kept_in_use"|"missing"|"failed", ...}}`，`worktree.outcome == "failed"` 时提示「会话已删除，工作树目录清理失败已保留」。无 worktree 会话保持原删除流程。
  - Worktree 磁盘清理（P2）：`GET /worktrees` 列路径/分支/大小/会话数，`POST /worktrees:remove` `{path, delete_branch?}`（`40937` 使用中）。

### 9.9 媒体查看器、链接标题卡、Markdown 表格/代码块/折叠打磨（低成本高体验）
- **统一图片查看器**：替换现在只能静态缩略图缩放的 `RemoteImagePreview`（`TabView` `.page` 左右翻页 + 双指 pinch 缩放 1x–5x / 双击放大 + 「保存到相册」「分享原图」），历史用户图、工具 `media` 图、Markdown 图点击都接入。会话媒体字节一律用带鉴权的 `KimiClient` 下载（绝不裸 `AsyncImage` 打带鉴权的 relay URL 会 401）；图片缩略图磁盘缓存（ImageIO 生成 300px 缩略图存 Caches，点大图再看原图）；视频首帧可选 2 MiB `Range` prefix 抽帧（限制最多读 2 MiB，失败回退图标）。工具 `media` 数组直接渲染缩略图横条，解决 `ReadMediaFile`/截图不可见。历史非图片 `file_id` chip 改成 Button 点击下载（先试 `/media/{file_id}` 再试 `/files/{file_id}`）用 QuickLook 打开；`fileID == nil` 但已记录的 path 附件也可点。
  - 附件 `metadata` 小技巧：发 path 引用文件时在 prompt `metadata` 带 `"feral_file_paths": [{"name":"...","path":"/abs/..."}]`（服务端原样回传到 `user_message.metadata`），历史气泡据此恢复可点 `RemoteFileReference`（补齐 path 引用发出的附件在历史里消失的问题）；MIME 按 kind/后缀兜底。
- **打开文件路径**：Markdown `.environment(\.openURL, ...)` 拦截 `[文件](src/a.swift:42)`、`file://` 链接 → 统一 `openRemotePath(path, line?)`；`fs:stat` / `fs:stat_many` 实现 `fileSize` 预检（文件树 >2MB 提示生效）；`fs:read`（`length` 上限 2 MiB 预览，拿 `language_id`/`truncated`）预览文本，超会话根限制或 `/tmp` 路径时回退 `/fs:content`（先 Range/大小检查）。修复 `openFile` 里 `/` 开头绝对路径一律走 QuickLook 的 bug。
- **链接标题卡（2.11+）**：只取 `title`（主行）和 `site_name`（副行），升级现有 host `linkCard`（先秒开显示 host，拉到 title 无闪烁替换；失败保持原样）。客户端超时 **8s**，`UrlTitleCache` 200 条 FIFO / 10 分钟 TTL 只缓存非空 title / inflight 去重 / 并发 ≤2；`server_version < 2.11` 或 `endpointUnavailable` 记 per-server 负缓存不再发。**只承诺标题+站点名**（无 `og:image`/description）。
- **Markdown 表格与代码块**：
  - `FeralMarkdownTheme` `.table` 包 `ScrollView(.horizontal)` 横向滚动，加 `.contextMenu` 或上方小 Menu：「复制 Markdown 表格」（`configuration.content.renderMarkdown()`）与「复制为表格（可粘贴到 Numbers/Excel）」（`UIPasteboard` 同时写 `UTType.html` = `renderHTML()` 与 `plainText` = `renderPlainText()`）。
  - `CodeHighlightCache` 复用常驻 `Highlightr` 实例（串行 queue/actor 持有，深浅色复用 `setTheme`），不再每个代码块新建 `JSContext`；LRU 提到 128；超 8,000 字符分段高亮至 64,000 字符（超 64k 默认纯文本并提示），`CodeBlockCard` 加紧凑 Menu：自动换行/横向滚动切换（默认按平均行长或手机 wrap）、行号（横向滚动模式）、纯文本开关、「分享为文件」（按语言扩展名 `.swift/.py/.ts/.txt` 导出）。
  - Mermaid 全屏查看：缓存 SVG 字符串，点图打开全屏 sheet 用可交互 `WKWebView` 加载本地 SVG（矢量缩放平移不糊）+「分享 PNG」+「复制源码」。
  - 用户气泡默认 `lineLimit(10)` 展开/收起 + `.textSelection(.enabled)`；`RemoteActivitySheet` 的 reasoning 默认折叠并显示「思考了 N 秒」（解 `reasoning.duration_ms`）+ 顶部「全部展开/收起」；工具 output/input 限高 ~240pt 内滚 + 复制按钮；`input_text`/`output` delta 累计缓冲上限 2 MiB（超出保留尾部并标截断防内存无限涨）。
- **上下文构成透视与轮次 token**：
  - 上下文胶囊放到状态 chip 条上（显示 `上下文 xx%` 或 `xxk`），点击打开 Sheet 拉 `/context/summary` + `/context/items?limit=50`：`groups.role` 映射中文（`system` 系统提示、`definition` 工具定义、`user` 用户消息、`skill` 技能指令、`reminder` 系统提醒、`compaction` 压缩摘要、`tool` 工具输出、`assistant` 助手回复）画堆叠条 + 图例百分比；明细列表**按 `id` 去重**（`context/items` 在传 `role` 时 `items` 会含工具且顶层 `tools` 也含工具，必须去重防重复展示/重复算 token）；点某块拉 `/context/items/{item_id}` 看 `parts` 文本（限高内滚可复制）。
  - `KimiTurnDTO` 补 `usage`（`{input_other, output, input_cache_read, input_cache_creation}` 用 **Double** 解码兼容 Int）→ 轮次底部小字 `↑ 入 12.3k（缓存 85%） · ↓ 出 1.4k`（点开看四项精确值），不伪造美元成本（KAP `totalCostUsd` 恒 0）。

---

## 10. 源码核准勘误与落地补充（K1–K3 实现与测试核对结论）

1. **`question` answers 的 `multi_with_other` 字段是 `other_text`**（`question.ts`），不是前文写的 `text`；`other` 类型的文本字段才是 `text`。`multi` 的 `option_ids` 至少 1 个。interaction 回复 `question` body 要求 `kind: "question"` 且 `answers` 与 `dismissed: true` **严格二选一**（不要同时传 `answers` 和 `dismissed`）。以上已在 `KimiKit.KimiQuestionLogic` 实现并单测——下游 K4/K8 构造 question body 一律调用 `KimiQuestionLogic`（用其公开返回的 body 对象），不要手拼字典！
2. **`imageSourceSchema` 支持 `base64/file/session_media/path/url`**（image 与 video 共用 source）；普通 `type:"file"` 块 `file_id` 与 `path` 严格二选一，带 `file_id` 时 `name`、`media_type`、`size` 三个必填（缺 size 宁可报错不瞎填 0）。图片的 `file_id`/`path` 一律编成 `type:"image"` + `source`（K3 `KimiPromptBuilder` 已做）。
3. **Goal 字段大小写两套**：WS `goal` 帧与 `goal` 状态字段是 snake_case（`completion_criterion`、`turns_used`），但 **`CreateGoal`/`GetGoal` 工具 output 文本 JSON 是 camelCase**（`completionCriterion`、`turnsUsed`）；`goal_start` 审批 `tool_input_display` 的 `completionCriterion` 也是 camelCase。读取工具输出用 `KimiGoalLogic.parseGoalFromToolOutput`（已双兼容）。
4. **枚举关联值调用**：`KimiApprovalAction.approveOnce(feedback:)` / `.approveSession(feedback:)` / `.reject(feedback:)` 带默认关联值，调用时必须带括号如 `.approveOnce(feedback: msg)` 或 `.approveOnce()`，裸写 `.approveOnce` 在 Swift 是函数引用无法转类型。`KimiApprovalAction`/`KimiPlanAction` 把字典转成 body 的方法名以 `task-K3-report.md` 签名清单为准（如 `bodyObject()`）。
5. `KimiSubagentKey.parse` 只返回非 main 的 scope（`parse("s::main") == nil`）；需要无条件拿 `(纯sessionID, agentID)` 用 `KimiSubagentKey.resolveScope`（普通 `"s"` → `("s", "main")`）。`KimiSubagentSupport` 中 item 上的 `agent_id`（`item.agentId`）是该消息所属 agent（owner），不是子代理子 id；子代理 id 在 `agent_refs` / `child_agent_id`。
6. `KimiError` 与 `KimiHTTPClient.raw`（K2-fix 后）：
   - `KimiHTTPClient.raw` 新增默认参数 `expectErrorEnvelopeOn200: Bool = false`——**只有 `:export` 这类 HTTP 200 也可能返回 JSON 错误信封的接口才传 true**（或先用 raw 拿 response 检查 `content-type` 与 `PK\x03\x04`）；`/fs:content`、`:download`、`/files/`、`/media/` 等文件下载必须保持默认 false（用户 `.json` 文件本身含 `"code":500` 不能被误判抛错！）。
   - direct 模式 `KimiHTTPClient` 无 `directToken` 且无 `authTokenProvider` 时不带 Authorization header（不会把云端 refresh token 发到 `http://` 直连地址）。
