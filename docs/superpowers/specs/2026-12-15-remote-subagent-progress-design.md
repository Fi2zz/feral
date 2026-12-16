# 远程子代理进度与下钻设计

- 日期：2026-12-15
- 状态：已实现（2026-12-16）
- 范围：`Feral/Core/Remote`、`Feral/Features/Remote`、`FeralTests`
- 方案：下钻型（已选）
- 规模：项目级

## 1. 为什么做

Chat 模式的子代理已经有胶囊、助手招募卡和实时思考/搜索/工具详情。Computer 模式连 OpenCode
时还没有：根会话里 `task` / `subagent` 工具调用只被当成普通工具计数，子会话的 SSE 事件被
忽略，`session.created` 的 `parentID` 和工具调用里的 `sessionID` 也没有解析；现在只有子代理
发来的权限/表单会在卡片上标「子代理」。

结果是在手机上只能看到根任务在跑，看不到它派出的子代理是谁、在做什么、跑完没有，也无法进入
子代理自己的会话看过程。

这次给 **OpenCode 远程会话**补上「下钻型」子代理进度：

1. 根会话消息流里出现子代理卡片，实时显示名字、任务和运行状态。
2. 输入框上方出现运行中子代理数量提示。
3. 点子代理卡片可以下钻到只读的子代理会话，看它自己的消息、思考、工具轨迹和实时更新。

能做到的就有，没有的就不做：Kimi Code 不提供子会话能力，保持现状。

## 2. 目标

- 根会话里，`task` / `subagent` 工具调用以独立卡片呈现，不再只混在「工具调用」摘要里。
- 卡片显示：
  - 子代理标题：优先子会话标题，其次工具输入里的 agent 名，最后回退「子代理」。
  - 任务说明：工具输入里的 `description`（有就显示）。
  - 实时状态：启动中 / 运行中 / 等待你的输入 / 已完成 / 失败。
- 点子代理卡片弹出只读的「子代理会话」sheet：
  - 头部显示标题、agent 名、当前状态。
  - 正文复用远程消息流，展示子代理自己的消息、思考、工具调用和正文。
  - 运行中继续接收 SSE 增量更新；结束或重新打开时用 REST 最新页校正。
  - 显示属于这个子代理的待处理权限/表单卡，可直接回复。
  - 运行中提供「停止子代理」。
  - 子代理里如果又派了子代理，同样出现卡片并可继续下钻。
- 输入框上方显示运行中/等待输入的子代理数量条，滚离卡片时也能看到总体进度。
- 历史会话重新打开时，已经结束的子代理卡片仍然存在并可点开回看。
- Kimi Code 完全不显示这些 UI，原有 `task` 工具展示保持原样。

## 3. 非目标

- 不给 Kimi Code 做子代理：relay 没有暴露子会话列表、子会话消息或子代理实时事件。
- 不改 Chat 模式的子代理（已有自己的一整套 UI 和落库）。
- 不把子代理加进电脑会话列表、搜索、Catch Up 或通知。
- 不在子代理会话里提供输入框、模型/agent 切换、重命名、删除、归档、fork、导出。
- 不做子代理会话的持久化缓存；只放当前进程内存，重新打开时从电脑重新拉。
- 不做子代理会话的「加载更早」分页；只拉最新一页并实时更新。
- 不把子代理并入 Shell/后台任务面板；数量条只统计子代理。
- 不处理「超过 100 个子代理」或「子会话列表接口失败且没有任何事件/工具元数据」这类边角发现；
  这类情况退回已有信息，不破坏根会话。

## 4. 反目标

- 不能因为子代理列表/元数据请求失败就让根会话报错、空屏或弹 toast。
- 不能在下钻子代理时改变 `selectedSessionID`，导致根会话的消息、滚动位置、输入框或待处理
  请求被重置。
- 不能给 Kimi Code 显示子代理卡片或数量条，也不能因此把 Kimi 的普通 `task` 工具藏掉。
- 不能每次 SSE 事件都发一轮 REST 请求造成请求风暴。
- 不能对 `location[directory]` 做跨会话 fan-out 读取。
- 不能把子代理会话内容写进 SwiftData、本地搜索或持久化缓存。

## 5. 约束

- iOS 26，SwiftUI，Swift 语言模式 5（`SWIFT_STRICT_CONCURRENCY: minimal`），不新增依赖。
- 远程接口只支持 OpenCode V2；已确认可用的能力：
  - `GET /api/session?parentID=<id>&order=desc&limit=100`：列出子会话，字段与根会话相同，
    含 `parentID`、`title`、`agent`、`location.directory`、`model`。
  - `GET /api/session/{id}`：单个子会话元数据。
  - `GET /api/session/{id}/message`：子会话消息，支持游标。
  - `GET /api/session/active`：所有运行中的 session ID，包含子代理会话。
  - `/api/event` 是全局 SSE：子代理的 `session.execution.*`、`session.text.delta`、
    `session.reasoning.delta`、`session.tool.*` 以及 `session.created`（含 `parentID`）都会到达。
  - REST 工具调用：`state.metadata.sessionID` 是子会话 ID，`state.input.description` 是任务说明，
    `state.input.agent` / `state.input.subagent_type` 是 agent 名（`task` / `subagent` 两种工具名
    都按子代理处理）。
  - SSE 工具事件：`session.tool.called` 带 `input` 对象，`session.tool.progress` /
    `success` / `failed` 带 `metadata`（含 `sessionID`）。
  - `/api/session/{id}/interrupt` 可停止子代理。
  - 子代理的权限/表单已经会归到根会话，`pendingPermissions` / `pendingForms` 里带真实
    `sessionID`。
- 根会话最多保留最近一页消息 + 已加载更早页；子代理发现以当前选中的根会话为界。
- 测试使用 swift-testing，复用现有 `TestStore` 约定，不新建 SwiftData 容器。

## 6. 方案

### 6.1 用户可选的三种形态

| 方案 | 内容 | 取舍 |
|---|---|---|
| A. 下钻型（已选） | 根会话子代理卡片 + 运行数量条 + 弹出只读子代理 sheet 看消息/思考/工具轨迹 | 工作量最大，但能真正看到子代理在做什么，接近 OpenCode 手机端 |
| B. 摘要型 | 只在根会话显示「N 个子代理运行中」和每个子代理当前状态，不打开子会话 | 实现小，但看不到子代理自己的过程，无法排查和跟进 |
| C. 最小型 | 只在工具调用里标出子代理在跑/完成/失败 | 改动最小，信息最少，不符合「看到进度」 |

选 A。用户已明确「做到下钻型，能做到的就有，没有的就不做」。

### 6.2 实现路线取舍（我们的决定）

1. **扩展现有 `RemoteMonitorStore`，不新建第二套 store 或第二条 SSE。**
   OpenCode SSE 本来就是全局的；一个 store 同时管理根会话、子代理元数据、活跃状态和子代理
   转录，复用现有重连、事件流、权限/表单和 lineage 逻辑。新开 store 会重复连接和重连逻辑，
   还会丢共享状态。
2. **下钻时保持根会话选中，子代理转录单独存放。**
   `selectedSessionID` 始终是根会话；子代理视图按子会话 ID 读取 store 里的独立转录，避免
   覆盖 `messages` / `inbox` / `pending*` / 滚动状态。
3. **子代理视图只读并独立成页。**
   不直接复用完整 `RemoteSessionView`（它带输入框、模型切换、上传和完整会话管理，语义和
   工作量都过重）。新写 `RemoteSubagentSheet`，由 `RemoteSessionView` 用 `.sheet(item:)` 弹出，
   不进入新导航栈或路由；复用 `RemoteTranscriptView` 和请求卡组件。
4. **能力开关按 provider 隔离。**
   `RemoteCapabilities` 新增 `subagentSessions`：OpenCode 为 `true`，Kimi Code 为 `false`。
   所有子代理解析、卡片、数量条、下钻都受它控制。
5. **发现分三层，互为兜底：**
   - `GET /api/session?parentID=` 递归列子会话（主路径，能拿到标题/agent/目录，支持嵌套）。
   - 根/子消息里的 `task` / `subagent` 工具元数据 `sessionID`（历史回看、列表失败时的兜底）。
   - SSE `session.created(parentID)`（运行中新出现的子代理）。
6. **状态以 server 为准：**
   - 运行中：`activeSessionIDs`（已有 `/api/session/active` + SSE `executionStarted/Ended`）。
   - 等待输入：`pendingPermissions` / `pendingForms` 里 `sessionID == 子会话 ID`。
   - 失败/完成：工具调用状态（`failed` → 失败，`succeeded` → 已完成）+ 是否仍活跃。

## 7. 详细设计

### 7.1 数据模型

#### `RemoteCapabilities`（`Feral/Core/Remote/RemoteModels.swift`）

新增：

```swift
var subagentSessions: Bool
```

- `.openCode`：`true`
- `.kimiCode`：`false`

#### `RemoteTool`

新增可选字段，全部带默认值 `nil`（不破坏现有构造）：

```swift
var subagentSessionID: String? = nil
var subagentAgent: String? = nil
var subagentDescription: String? = nil
```

辅助判断：

```swift
var isSubagentCall: Bool {
    let name = name.lowercased()
    return name == "subagent" || name == "task"
}
```

#### `RemoteSubagentToolInfo` / `RemoteEvent`

新增一个可选的、可 JSON 安全传递的小结构：

```swift
nonisolated struct RemoteSubagentToolInfo: Equatable, Sendable {
    var sessionID: String?
    var agent: String?
    var description: String?
}
```

- `RemoteEvent.sessionCreated` 增加 `parentID: String?`：
  `case sessionCreated(sessionID: String, parentID: String? = nil)`
  - 解码 `data.parentID`；`session.forked` 仍视为根会话（`parentID: nil`）。
- `RemoteEvent.tool` 增加 `subagent: RemoteSubagentToolInfo?`（其他 provider 传 `nil`）。
  - `session.tool.called`：从 `data.input` 解出 `description`、`agent` / `subagent_type`。
  - `session.tool.progress` / `success` / `failed`：从 `data.metadata.sessionID` 解出子会话 ID。
  - 同一 tool 的多次事件要合并：后到的 `sessionID` 不能把已有的 `agent/description` 抹掉。

#### REST 工具解析（`RemoteClient`）

- `ToolStatePayload` 增加 `input: ToolInputPayload?`，`ToolMetadataPayload` 增加
  `sessionID: String?`。
- `ToolInputPayload` 宽松解码 `description`、`agent`、`subagent_type`（不是任务工具时忽略）。
- `message(from:)` 组装 `RemoteTool` 时，对 `name == "task" || name == "subagent"` 填入
  `subagentSessionID`、`subagentAgent`、`subagentDescription`；其他工具不填。

#### `RemoteCachedTool`（`RemoteCache.swift`）

- 增加 `subagentSessionID`、`subagentAgent`、`subagentDescription` 三个可选字段。
- 编码时写入；解码用 `decodeIfPresent`，旧缓存没有这些字段也能读。
- 这样断网重开时根会话里的子代理卡片仍能显示，只是不能加载子会话内容。

#### `RemoteAPI`

新增要求，并给默认实现（Kimi 不需要实现）：

```swift
func childSessions(server: RemoteServer, parentID: String) async throws -> [RemoteSession]
```

- 默认返回 `[]`。
- `RemoteClient` 实现：`GET /api/session?parentID=<parentID>&order=desc&limit=100`，
  映射为 `RemoteSession`，过滤掉 `id == parentID` 的异常数据。
- 不在 `fetchSessions` 里混入子会话；根列表继续 `parentID=null`。

#### 展示模型（纯函数，可测）

```swift
nonisolated enum RemoteSubagentPhase: Equatable, Sendable {
    case starting   // 工具刚发起，还没拿到子会话 ID
    case running
    case waiting    // 这个子代理有待处理的权限/表单
    case done
    case failed
}

nonisolated struct RemoteSubagentCardModel: Identifiable, Equatable, Sendable {
    let id: String              // 工具调用 id
    let sessionID: String?      // 子会话 id；nil 时不可下钻
    let title: String
    let detail: String?
    let agent: String?
    let phase: RemoteSubagentPhase
}
```

`RemoteSubagentPresenter`（新文件，纯函数）：

- 输入：`tools`、`subagentSessions`、`activeSessionIDs`、`pendingPermissions`、
  `pendingForms`、`supportsSubagents`、`selectedSessionID`。
- `supportsSubagents == false` 时返回空数组。
- 只处理 `tool.isSubagentCall` 的调用。
- 状态判定优先级：
  1. 工具状态 `.failed` → `.failed`
  2. 对应子会话有待处理权限或表单 → `.waiting`
  3. 已知子会话 ID 且 `activeSessionIDs` 包含它 → `.running`
  4. 工具状态 `.succeeded` → `.done`
  5. 工具状态 `.running` 且还没有子会话 ID → `.starting`
  6. 其余运行中 → `.running`
- 标题/说明：
  - 标题 = 子会话 `displayTitle`（非空且不是占位）→ `capitalized(agent)` → 「子代理」。
  - 说明 = `subagentDescription` 非空 → 否则在有标题时用 agent 名补充。
- 排序保持工具出现顺序，不按状态重排。
- 提供 `barSummary(...)` 计算根会话数量条：
  - 统计当前选中根会话家族里所有后代子会话（含嵌套）中活跃的 ID；`waiting` 单独统计；
  - 再加上根消息里仍在 `.starting`、还没有子会话 ID 的子代理工具调用；
  - 去重后得到 `(active, waiting)`，供 UI 显示。
- 这些纯函数不依赖 SwiftUI / store，单测直接测。
- Store 提供 `subagentCard(parentSessionID:toolID:) -> RemoteSubagentCardModel?`：在根 `messages`
  （`parentSessionID == selectedSessionID`）或对应子代理转录里找工具调用，再用 presenter 计算当前
  卡片状态。子代理 sheet 用它取实时 `phase`、标题和 `agent`，不依赖打开 sheet 时的快照。

### 7.2 Store 状态与发现

在 `RemoteMonitorStore` 增加（均为当前根会话作用域）：

```swift
private(set) var subagentSessions: [String: RemoteSession] = [:] // 当前家族发现的所有子会话
private(set) var subagentTranscripts: [String: RemoteSubagentTranscript] = [:]
private var subagentFamilyGeneration = 0
private var loadingSubagentMetadata: Set<String> = []
private var loadingSubagentTranscripts: Set<String> = []
```

```swift
nonisolated struct RemoteSubagentTranscript: Equatable, Sendable {
    var messages: [RemoteMessage] = []
    var isLoaded = false
    var isLoading = false
    var error: String?
    /// 服务端删除了这个子会话：保留已加载消息作为快照，但不再拉取和实时更新。
    var isUnavailable = false
}
```

另外增加：

```swift
private(set) var connectionGeneration = 0          // 每次成功 connect 递增
private(set) var subagentError: String?            // 子代理页自己的错误通道
func clearSubagentError()
```

- `connect()` 成功进入 `.connected` 时 `connectionGeneration += 1`。
- `subagentError` 只给子代理页用，避免与根会话的 `sendError` 抢消费；见 7.4。
- `sessionDeleted` 的处理见 7.3：保留已加载转录并标 `isUnavailable = true`，不立即清空消息。

#### 发现时机

- `select(sessionID)`：清空 `subagentSessions` / `subagentTranscripts`，递增
  `subagentFamilyGeneration`；`loadDetail` 后异步调用 `refreshSubagentFamily(for: sessionID)`。
- `refresh()` / 重连后：重新刷新当前根会话家族。
- `executionEnded(root)`：根会话刷新后刷新家族。
- `executionEnded(child)`：不重载根消息；更新活跃集合，必要时刷新该子代理转录。
- `sessionCreated(sessionID, parentID)`：
  - `parentID == nil`：保持现有根会话刷新行为。
  - `parentID` 属于当前家族：加入 `subagentSessions`（必要时 `api.session` 补全元数据），
    不做整页根刷新。
- `sessionDeleted(sessionID)`：若是当前选中的根会话，沿用现有清理；若是家族里的子代理：
  - 把该子代理及已知后代从 `subagentSessions` 移除，清掉它们在 `parentIDs` 里的条目；
  - 已有转录不删除，标 `isUnavailable = true`，保留消息作为快照；尚未加载的就不创建；
  - 从 `pendingPermissions` / `pendingForms` 移除 `sessionID` 属于该子树的项（之后照常
    `refreshPending` 兜底）；
  - 打开着的子代理页保留在栈里：显示已有消息，顶部加一条「子代理会话已结束或不可用」提示，
    隐藏停止按钮，不再发请求、不再接收实时更新。
- `sessionRenamed` / `sessionMoved`：同步更新 `subagentSessions` 中对应条目。
- 工具事件里出现新的 `subagentSessionID`：`parentIDs[child] = event.sessionID`；若元数据未知，
  调 `ensureSubagentSession(id:parentID:)` 拉一次 `api.session`（去重，不阻塞 UI）。

#### `refreshSubagentFamily(for rootID: String) async`

仅当 `capabilities.subagentSessions` 为真且 `phase == .connected` 时执行：

1. 递增/记录 `subagentFamilyGeneration`；记下当前根 ID，结果回来时根已切换或 generation 变了就丢弃。
2. 从根消息里的 `task/subagent` 工具元数据收集直接子会话 ID，写入 `parentIDs`，并作为 BFS 种子。
3. 用 `api.childSessions(server:parentID:)` 从 `rootID` 开始做有界 BFS：
   - 最多收集 100 个子会话；队列中每个 parent 最多并发 3 个请求。
   - 过滤 `id != rootID`；遇到重复 ID 不重复入队；遇到环直接跳过。
   - 每个结果写入 `subagentSessions[id]`，并在 `parentIDs` 记录 `parentID`。
   - 单个 child 列表失败静默跳过，不影响其他节点，也不设 `sendError`。
4. 合并而不是清空：已经通过工具元数据/事件发现的条目保留；新结果覆盖同 ID 的标题/agent/目录。
5. 对工具元数据里有、但列表没返回的 ID，调 `ensureSubagentSession` 逐条补元数据（最多同样数量上限，去重）。
6. **`applySessions` 不要清掉已发现的子会话 parentID**：把根列表的 parentID 合并进现有
   `parentIDs`（或刷新后重新补子会话 lineage），保证子代理权限/表单的 `rootSessionID` 仍能归到根。

#### `ensureSubagentSession(id:parentID:) async`

- 已在 `subagentSessions` 或有正在进行的请求时直接返回。
- 调 `api.session(server:id:)` 成功则存入并记 `parentIDs[id] = session.parentID ?? parentID`。
- 失败静默（404/断网都只是少一张可点开的卡片，不影响卡片状态）。

#### 子代理转录加载

```swift
func openSubagent(_ sessionID: String) async
func reloadSubagentTranscript(_ sessionID: String) async
func stopSubagent(_ sessionID: String) async
```

- `openSubagent`：若对应 transcript 不存在则创建；若已存在且 `isUnavailable == true`，直接返回；
  否则加载最新一页 `api.messagesPage(server:sessionID:cursor:nil)`。
  - 成功：`merge` 到 `subagentTranscripts[sessionID]`（复用根会话的合并规则：以最新页为权威，
    保留已有消息按 id 去重，保留尾部尚未被快照覆盖的消息），设置 `isLoaded = true`、`error = nil`。
  - 失败：保留已有消息（如果之前加载过），设置 `error`（中文错误文案）；视图显示错误和重试。
  - 同时确保子会话元数据存在（不知道目录/标题时用 `api.session` 补）。
  - 加载期间到来的 SSE 事件仍然写入该 transcript；加载完成后用合并规则合并，避免覆盖实时增量。
- `reloadSubagentTranscript`：只对已加载/正在查看且 `isUnavailable == false` 的 transcript 重拉
  最新页；用 generation 和去重集合防止并发重复请求；用于子会话 `executionEnded`、重连和重试。
- 重连恢复：打开的 `RemoteSubagentSheet` 观察 `store.connectionGeneration`，变化后调用
  `reloadSubagentTranscript(sessionID)`。这样只刷新当前显示着的子代理 sheet，不遍历所有加载过
  的转录，也不需要 store 维护额外的「当前子代理」路径状态。
- `stopSubagent`：调 `api.interrupt(server:sessionID:)`；失败写入 `subagentError`（不是
  `sendError`）。

#### 子代理图片/文件

- `loadRemoteImage` 泛化为按 `sessionID` 操作（根会话用 `selectedSessionID` 包装，子代理视图传
  子会话 ID），保持图片缓存和去重逻辑不变。
- 子代理里的文件预览复用现有 `readFile` / `readFileData` / QuickLook / 文本 sheet，目录优先用
  子会话 `directory`，缺失时退回父会话目录。**不要**为了取目录调用 `location[directory]` 读。

### 7.3 实时事件路由

`handle(_ event:)` 调整：

- `executionStarted(sessionID)` / `executionEnded(sessionID)`：
  - 始终更新 `activeSessionIDs`。
  - `sessionID == selectedSessionID`：沿用现有根会话行为，另在刷新时刷新家族。
  - `sessionID` 是已知/已加载的子代理：
    - `executionEnded` 时调用 `reloadSubagentTranscript(sessionID)`（只在 `isLoaded` 或
      transcript 存在时），不调用根会话 `refresh()`，避免每结束一个子代理就整页重拉根会话。
    - `executionStarted` 只更新活跃集合即可。
- `textDelta` / `reasoningDelta`：
  - 根选中会话：现有逻辑。
  - 其他 sessionID：若 `subagentTranscripts[sessionID] != nil`，更新该 transcript 的对应消息
    （不存在则按现有 `updateMessage` 规则插入一条 assistant 消息）。
- `tool`：
  - 根选中会话：现有逻辑；同时把 `subagent` 信息合并进对应 `RemoteTool`（不能覆盖已有字段），
    并把新 `subagentSessionID` 记入 `parentIDs` / 触发 `ensureSubagentSession`。
  - 其他 sessionID：若存在 transcript，同样合并工具状态和子代理元数据；如果该子代理又派了
    孙代理，孙代理卡片会从该 transcript 的工具元数据里长出来。
- `sessionCreated`：见 7.2；Kimi 的 `parentID` 为 nil，保持现有根刷新行为。
- `sessionDeleted`：若是子代理，按 7.2 做墓碑处理：移除元数据/lineage/相关待处理请求，已加载
  转录保留消息并标 `isUnavailable = true`；若当前打开着这个子代理视图，视图保留已有消息并显示
  会话已结束/不可用，不强行弹栈。
- `sessionRenamed` / `sessionMoved`：同步子会话元数据。

所有异步发现/加载都要检查 generation 和 `selectedSessionID`，切换根会话或断开后丢弃旧结果。

### 7.4 UI

#### 根会话消息流里的子代理卡片

位置：`RemoteTranscriptView` 的 `turnRow`。

- 当 `capabilities.subagentSessions == true` 时，每个 turn 先渲染这个 turn 的子代理卡片
  （按工具顺序），再显示普通活动摘要和正文。
- 子代理工具调用不再计入普通工具摘要和 `RemoteActivitySheet`（过滤 `isSubagentCall` 的
  tools 后再调用 `RemoteActivitySummary` / 渲染工具行）；Kimi 能力关闭，完全保持原逻辑。
- 卡片样式沿用 Chat 招募卡的轻量圆角卡片（不叠玻璃），整行可点，最小高度 44：

```text
┌────────────────────────────────────┐
│ ⏳ Explore                    运行中 › │
│ 检查登录流程和令牌刷新逻辑              │
└────────────────────────────────────┘
```

- 左侧状态图标：
  - `.starting` / `.running`：`ProgressView`（小号）
  - `.waiting`：`questionmark.circle.fill`（橙色）
  - `.done`：`checkmark.circle.fill`（绿色）
  - `.failed`：`xmark.circle.fill`（红色）
- 状态文案（右侧）：
  - `.starting`「启动中」；`.running`「运行中」；`.waiting`「等待你的输入」；
    `.done`「已完成」；`.failed`「失败」。
- 标题单行，任务说明最多 2 行；没有 `sessionID` 时右侧不显示 chevron，整卡禁用，但状态文案
  仍更新。
- 有 `sessionID` 时点击触发 `onOpenSubagent(sessionID)`；无障碍标签包含标题和状态，
  hint 为「打开子代理会话」。
- 历史回看：根消息缓存/最新页里工具元数据带 `subagentSessionID` 时同样渲染卡片；若子会话
  已被服务器删除，点开后视图显示读取失败与重试，不崩溃。

#### 运行中子代理数量条

位置：`RemoteSessionView` 的 `bottomBanners` 顶部（输入框上方、权限/表单卡之前），仅 OpenCode。

- 数据来自 `RemoteSubagentPresenter.barSummary(...)`；`waiting > 0` 优先显示等待：
  - `waiting > 0`：`questionmark.circle.fill`（橙）+「N 个子代理等待你的输入」
  - 否则 `active > 0`：`ProgressView`（小号）+「N 个子代理运行中」
  - 都是 0：不显示任何条
- 样式为轻量横条（`.secondary.opacity(0.06)` 圆角、水平 padding 12），不拦截点击；进度明细看
  卡片和子代理 sheet。
- 数量包含当前家族里的嵌套运行中子代理，以及仍在启动、尚未拿到子会话 ID 的直接子代理工具。

#### 子代理会话 sheet `RemoteSubagentSheet`

通过 `RemoteSessionView` 的 `.sheet(item:)` 弹出，不改变 `HomeView` 的 `[RemoteSession]` 路径
类型，不挂 `navigationDestination`，也不推入任何导航栈。sheet 内不套 `NavigationStack`、
不做页面跳转，只用简单顶部栏展示标题/关闭/停止按钮。参数：

```swift
struct RemoteSubagentTarget: Identifiable, Hashable {
    let parentSessionID: String
    let toolID: String
    let sessionID: String
    let fallbackTitle: String
    let fallbackDetail: String?
    let fallbackAgent: String?
    let fallbackDirectory: String

    var id: String { "\(parentSessionID)/\(toolID)" }
}

struct RemoteSubagentSheet: View {
    let store: RemoteMonitorStore
    let target: RemoteSubagentTarget
    let onOpenFile: (String, String) -> Void   // 或页面内自行处理预览
}
```

- target 带 `parentSessionID + toolID`，用来在父转录里找生成这个子代理的工具调用；带 fallback
  字段，保证子会话元数据还没加载时也能先显示标题/说明/agent/目录。实时状态更新逻辑：
  - 每次渲染通过 `store.subagentCard(parentSessionID: target.parentSessionID, toolID: target.toolID)`
    取实时卡片；卡片不存在（例如父会话已切走）时退回 fallback 字段，状态由
    `activeSessionIDs` 和已加载的转录推断。
  - `agent` 标签优先子会话元数据 `subagentSessions[id]?.agent`，否则 `fallbackAgent`，再否则不显示。
  - 嵌套下钻时，父会话是当前子代理的 `sessionID`，父转录就在 `subagentTranscripts[parentSessionID]`
    里，同一套查找成立。
- 顶部栏（sheet 内简单 `HStack`，不依赖导航栏）：
  - 左侧：子代理标题（优先 `subagentSessions[sessionID]?.displayTitle`，否则 `fallbackTitle`）
    和关闭按钮（现有 `CloseButton` 或「完成」）。
  - 右侧：运行中且未不可用时显示「停止子代理」按钮（`stop.fill` 或文字）。
  - 换行/下方：状态图标 + 状态文案（启动中/运行中/等待你的输入/已完成/失败）+ agent 名（有就显示）。
- sheet 展示：`.presentationDetents([.large])`、`.presentationDragIndicator(.visible)`，下拉可关。
- `transcript.isUnavailable == true` 时，在状态头下方显示「子代理会话已结束或不可用」提示，
  保留已有消息，不显示停止按钮，不自动重试。
- 正文：
  - 加载中且没有消息：居中 `ProgressView` +「正在加载子代理会话…」。
  - 加载失败且没有消息（且未不可用）：错误文案 +「重试」按钮（调 `reloadSubagentTranscript`）。
  - 空且不运行：「等待子代理输出…」。
  - 否则复用 `RemoteTranscriptView`：
    - `messages` 来自 `store.subagentTranscripts[sessionID]?.messages ?? []`
    - `isWorking = store.activeSessionIDs.contains(sessionID)`
    - `models = store.models`
    - 子代理内再出现子代理卡片时同样可点击，递归弹出新的 `RemoteSubagentSheet`（在 sheet
      内容上再挂 `.sheet(item:)`，逐层关闭返回上一层）
    - 复用消息流里的思考/工具摘要/工具 sheet；文件预览和图片懒加载按 7.2 处理
  - 子代理 sheet 里的 `onLoadImage` / 文件预览按子会话 ID 和目录处理。
- 底部待处理请求：
  - 过滤 `store.pendingPermissions` / `store.pendingForms` 中 `sessionID == 当前子代理` 的项，
    复用 `RemotePermissionCard` / `RemoteFormCard`。
  - 回复时给 store 方法传 `errorScope: .subagent`（默认 `.root`，根会话调用方不变），失败写入
    `subagentError`；成功仍按现有逻辑移除卡片、刷新 pending。
  - `form.isGlobal` 不在这里展示，留给根会话。
  - 没有请求时不占空间。
- 顶部栏里的「停止子代理」按钮：当 `store.activeSessionIDs.contains(sessionID)` 且转录未标记
  不可用时显示，点击调用 `store.stopSubagent(sessionID)`；失败写入 `subagentError`。
  - 不再提供其他操作。
- 错误呈现：
  - 子代理 sheet 只观察 `store.subagentError`，在页面内 toast 并 `clearSubagentError()`；根
    `RemoteSessionView` 继续只观察 `store.sendError`。sheet 盖在根页面上时两者也不会互相抢着清错。
- 生命周期：
  - `.task(id: sessionID)` 调 `store.openSubagent(sessionID)`（如果已有 transcript 也重拉一次
    最新页以保证最新；`isUnavailable` 时不请求）；不调用 `store.select`，不改
    `selectedSessionID`、不写 viewed。
  - `.onChange(of: store.connectionGeneration)` 调 `store.reloadSubagentTranscript(sessionID)`，
    用于断线重连/切后台回来后的最新页校正；`isUnavailable` 时跳过。
  - 不主动 `store.setDetailVisible(false)`；根页面留在 sheet 下面。
- 视觉结构：

```text
┌──────────────────────────────────┐
│ 子代理 · Explore            [停止] 完成 │
│ ⏳ 运行中 · Explore                 │
│                                  │
│  用户消息                          │
│  思考 / 工具调用摘要 → 工具 sheet    │
│  子代理正文（流式）                  │
│                                  │
│  [属于这个子代理的权限/表单卡]        │
└──────────────────────────────────┘
```

### 7.5 展示 / 生命周期

- 根会话卡片点击 -> `RemoteSessionView` 用当前根会话 ID + 卡片 `id`、`sessionID`、`title`、
  `detail`、`agent` 和根目录组装 `RemoteSubagentTarget`，设置 `@State var openedSubagent:
  RemoteSubagentTarget?`，页面挂 `.sheet(item: $openedSubagent) { target in
  RemoteSubagentSheet(store: store, target: target, ...) }`。不修改 `HomeView` 的
  `[RemoteSession]` 路径，也不用 `navigationDestination`。
- 子代理 sheet 内的子子代理用同一个 `RemoteSubagentTarget` 结构（`parentSessionID` = 当前子代理
  ID，目录用其 `directory` 或父目录回落），sheet 内容自己持有 `@State var openedChild:
  RemoteSubagentTarget?` 并挂 `.sheet(item:)`，支持递归弹出；关闭子 sheet 回到父 sheet。
- 切换根会话（返回列表再进另一个）时清空旧家族和子代理转录；同一根内反复打开/关闭 sheet 保留
  内存状态，每次 `.task` 打开时刷新最新页。
- 断开/进入后台沿用现有 `suspend()`；重新连接后 `select`/`refresh` 重新发现家族。子代理内存
  状态可随根会话保留，但不要假定断线期间事件完整，重连后以 REST 最新页为准。

## 8. 文件变更清单

| 文件 | 变更 |
|---|---|
| `Feral/Core/Remote/RemoteModels.swift` | `RemoteCapabilities.subagentSessions`；`RemoteTool` 三个子代理字段与 `isSubagentCall`；`RemoteSubagentToolInfo`、`RemoteSubagentPhase`、`RemoteSubagentCardModel`、`RemoteSubagentPresenter`（或拆新文件） |
| `Feral/Core/Remote/RemoteEvent.swift` | `sessionCreated(parentID:)`；`tool` 带子代理信息；解码 `session.created.data.parentID`、工具事件 `input` / `metadata` |
| `Feral/Core/Remote/RemoteClient.swift` | REST 工具 `state.input` / `state.metadata.sessionID` 解析；实现 `childSessions(server:parentID:)`；`RemoteAPI` 默认扩展 |
| `Feral/Core/Remote/RemoteMonitorStore.swift` | 子代理家族发现（BFS/合并/上限）、`subagentSessions` / `subagentTranscripts`、事件路由、`openSubagent` / `reloadSubagentTranscript` / `stopSubagent`、`parentIDs` 合并、图片加载按 sessionID 泛化 |
| `Feral/Core/Remote/RemoteCache.swift` | `RemoteCachedTool` 子代理字段（向后兼容解码） |
| `Feral/Features/Remote/RemoteTranscriptView.swift` | 渲染子代理卡片；OpenCode 模式下子代理工具不计入普通摘要/工具 sheet；递归打开回调 |
| `Feral/Features/Remote/RemoteSessionView.swift` | 传入卡片模型/回调、`.sheet(item:)` 弹出子代理并传递 `RemoteSubagentTarget`、数量条、保持根会话状态 |
| `Feral/Features/Remote/RemoteSubagentSheet.swift`（新） | 只读子代理会话 sheet（顶部栏、状态头、消息流、子代理请求卡、停止按钮、错误/重试、嵌套子代理再弹 sheet） |
| `Feral/Features/Remote/RemoteSubagentCard.swift`（新，可选合并） | 子代理卡片 + 数量条视图（便于预览/复用） |
| `FeralTests/RemoteEventTests.swift` | parentID、工具元数据/输入解码、合并 |
| `FeralTests/RemoteClientTests.swift` / `MockRemoteServer.swift` | `childSessions` 请求与 REST 工具元数据 |
| `FeralTests/RemoteMonitorStoreTests.swift` 或新 `RemoteSubagentTests.swift` | 家族发现、状态、事件路由、子代理转录、停止、缓存兼容、Kimi 关闭 |
| `FeralTests/RemoteActivitySummaryTests.swift` / 新 presenter 测试 | 子代理卡片状态/标题/数量条纯函数 |
| `FeralTests/RemoteProviderMigrationTests.swift` | `subagentSessions` capability |
| `docs/remote-opencode-port-backlog.md` | 第 8 项「远程子代理下钻」标记完成/移出待办 |
| `README.md` | Computer 能力说明补子代理进度与下钻（OpenCode） |

## 9. 测试与验收

### 自动化测试

1. **事件解码**：
   - `session.created` 带 `parentID` -> `.sessionCreated(sessionID:parentID:)`；fork 仍为 nil。
   - `session.tool.called` 的 `input.description/agent/subagent_type` 进入 `RemoteSubagentToolInfo`。
   - `session.tool.progress/success/failed` 的 `metadata.sessionID` 解码；后续事件不丢已有字段。
2. **REST 工具解析**：`task` / `subagent` 工具从 `state.metadata.sessionID`、`state.input` 得到
   子代理字段；普通工具不受影响。
3. **Presenter / 状态映射**：starting/running/waiting/done/failed 各分支、标题回退、无 sessionID
   不可下钻、数量条 active/waiting/嵌套计数、Kimi 关闭返回空。
4. **Store 家族发现**：
   - `childSessions` 递归返回子/孙会话写入 `subagentSessions` 与 `parentIDs`，上限与失败静默。
   - 工具元数据里有但列表缺失时用 `api.session` 补全。
   - 切换根会话清空旧状态并丢弃迟到结果。
   - `applySessions`/刷新不丢子会话 lineage；子代理权限/表单仍归到根会话。
5. **实时路由**：
   - 子会话 `textDelta/reasoningDelta/tool` 更新对应 transcript 而不动根 `messages`。
   - 子会话 `executionEnded` 更新活跃状态并重拉子代理转录，不整页刷新根。
   - `sessionCreated(parentID:)` 只加入当前家族；`sessionDeleted` 清理。
   - 子代理停止调用 `interrupt(sessionID: child)`。
6. **缓存兼容**：旧 `messages-*.json`（无子代理字段）可解码；新字段往返保存；子代理转录不写盘。
7. **Kimi 回归**：能力为 false，Kimi 的 `task` 工具仍在普通工具摘要里显示；不出现子代理卡片/数量条。

### 手测清单（OpenCode 电脑）

- 在 OpenCode 触发一个会派子代理的任务：根会话出现卡片「启动中」→「运行中」→「已完成」，
  数量条出现/消失。
- 点子代理卡片：能实时看到子代理的思考、工具调用和正文流式更新；结束后内容完整。
- 子代理请求权限/提问：根会话仍有「子代理」卡；子代理 sheet 底部也能直接批准/回答；卡片状态显示
  「等待你的输入」。
- 子代理运行中停止：从子代理 sheet 点「停止子代理」能停；根会话状态收尾正常，根任务继续汇总。
- 历史会话重开：子代理卡片仍在，点开可回看（若服务器已删除会显示错误和重试）。
- 一个子代理再派子代理：能继续弹出下一层 sheet，逐层关闭回到上一层。
- 关闭 sheet：下拉或点完成都能关，根会话滚动位置/输入框不变。
- Kimi Code 会话：不出现任何子代理卡片/数量条，原有工具显示不变。
- 断线重连/切后台再回来：根会话和已打开子代理都能恢复最新内容，无重复消息和幽灵转圈。

## 10. 构建者可以自行决定的小事

- 卡片/数量条的具体圆角、间距和字体沿用现有远程卡片风格即可。
- 家族发现的并发数、请求去重和短延迟合并的具体实现（只要满足 7.2 的上限和「不刷屏」要求）。
- 子代理视图里文件预览抽取成共享小组件还是少量复制现有逻辑。
- `RemoteSubagentCardModel` 放在 `RemoteModels.swift` 还是新文件。

## 11. 构建前评审的处理结果（我的决定）

评审提出的 4 个问题都不改变功能形态，按下面处理，已写进对应小节：

1. **子代理会话被删除**：不移除已加载转录；在 `RemoteSubagentTranscript` 上加
   `isUnavailable` 墓碑，保留消息只读展示，移除元数据/lineage/待处理请求并停止实时更新。
   见 7.2、7.3、7.4。
2. **子代理页如何取实时状态/agent**：sheet target 带 `parentSessionID + toolID` 和 fallback
   字段；页面通过 `store.subagentCard(parentSessionID:toolID:)` 在父转录里实时计算卡片状态，
   agent 优先子会话元数据、其次 fallback；嵌套下钻同样成立。见 7.1、7.4、7.5。
3. **重连后如何同步已打开子代理**：store 暴露 `connectionGeneration`（每次成功 connect 递增），
   `RemoteSubagentSheet` 监听变化并只重拉当前显示中的子代理转录，不遍历所有内存转录。见 7.2、7.4。
4. **展示方式**：用户确认用 sheet，不用导航栈/路由；点卡片由 `RemoteSessionView` 以
   `.sheet(item:)` 弹出 `RemoteSubagentSheet`，嵌套子代理逐层弹 sheet。见 7.4、7.5。
5. **子代理页错误被根页面抢清**：新增独立的 `subagentError` / `clearSubagentError()`；停止子代理
   和子代理 sheet 内的权限/表单回复传 `errorScope: .subagent` 走这个通道，根会话继续用
   `sendError`。见 7.2、7.4。
