# 远程子代理进度与下钻 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 Feral 的 Computer（OpenCode 远程）模式里展示子代理卡片、运行数量条，并支持只读子代理会话 sheet 下钻与停止。

**Architecture:** 扩展现有 `RemoteMonitorStore`（单一 SSE + 状态源）承载子代理家族发现、元数据、转录和实时事件路由；纯函数 `RemoteSubagentPresenter` 负责卡片状态与数量统计；UI 在 `RemoteTranscriptView` 渲染卡片，由 `RemoteSessionView` 用 `.sheet(item:)` 弹出 `RemoteSubagentSheet`，递归支持嵌套子代理。Kimi Code 通过 `RemoteCapabilities.subagentSessions == false` 完全关闭。

**Tech Stack:** iOS 26, SwiftUI, Swift 5 (`SWIFT_STRICT_CONCURRENCY: minimal`), swift-testing, XcodeGen (`make generate`), `xcodebuild` simulator tests.

**Spec:** `docs/superpowers/specs/2026-12-15-remote-subagent-progress-design.md`

## Global Constraints

- 不新增第三方依赖；不改 Chat 模式子代理；不为 Kimi Code 显示任何子代理 UI。
- 子代理不进入会话列表、搜索、Catch Up、通知；不写入 SwiftData / 本地搜索 / 缓存。
- 下钻不改变 `selectedSessionID`、不改根消息/滚动/输入框/待处理请求状态。
- 子代理发现/刷新失败静默，不设 `sendError`、不阻塞根会话。
- 所有异步子代理结果在根会话切换/断开/子代理删除后丢弃；有界 BFS 最多 100 个子会话。
- 子代理相关操作错误走独立 `subagentError`，根会话继续用 `sendError`。
- 保留现有未提交的 `LinkDetector` 改动，不触碰。

## Review Focus

- 根会话快速切换或断线时，迟到的子代理 BFS/转录结果不能污染新会话或已删除子代理。
- SSE 工具多次事件（called → progress → success/failed）必须合并且不能把已有 `agent` / `description` 抹掉。
- 子代理 `sessionDeleted` 后保留已加载消息作为墓碑，不再实时更新或重试，停止按钮隐藏。
- Kimi 的 `task` 工具保持原普通工具展示，不出现卡片/数量条/额外请求。
- 嵌套子代理：卡片、数量条、sheet 递归下钻和权限/表单卡归属必须正确。

---

### Task 1: 事件、模型、缓存基础

**Files:**
- Modify: `Feral/Core/Remote/RemoteModels.swift`
- Modify: `Feral/Core/Remote/RemoteEvent.swift`
- Modify: `Feral/Core/Remote/RemoteCache.swift`
- Test: `FeralTests/RemoteEventTests.swift`, `FeralTests/RemoteCacheTests.swift`（如不存在则新建 `RemoteSubagentCacheTests.swift`）

**Interfaces:**
- `RemoteCapabilities` 新增 `var subagentSessions: Bool`；`.openCode` true，`.kimiCode` false。
- `RemoteTool` 新增 `var subagentSessionID: String? = nil`, `var subagentAgent: String? = nil`, `var subagentDescription: String? = nil`, `var isSubagentCall: Bool`。
- `nonisolated struct RemoteSubagentToolInfo: Equatable, Sendable { var sessionID: String?; var agent: String?; var description: String? }`
- `RemoteEvent.sessionCreated(sessionID: String, parentID: String? = nil)`
- `RemoteEvent.tool(..., input: String?, subagent: RemoteSubagentToolInfo? = nil)`
- `RemoteCachedTool` 新增三个可选子代理字段，`decodeIfPresent` 兼容旧缓存。

- [ ] 写失败测试：`session.created` 解出 `parentID`；`session.tool.called` 的 `input.description/agent/subagent_type` 与 `progress/success/failed` 的 `metadata.sessionID` 解出 `subagent`；旧缓存 JSON 可解码、新字段往返保存。
- [ ] 运行目标测试确认失败。
- [ ] 实现模型字段、事件解码、缓存映射。
- [ ] 重跑测试通过并提交。

### Task 2: REST 子会话列表与工具元数据解析

**Files:**
- Modify: `Feral/Core/Remote/RemoteClient.swift`
- Test: `FeralTests/RemoteClientTests.swift` / 新建 `RemoteSubagentClientTests.swift`

**Interfaces:**
- `RemoteAPI` 增加 `func childSessions(server: RemoteServer, parentID: String) async throws -> [RemoteSession]`，协议扩展默认返回 `[]`。
- `RemoteClient.childSessions`：`GET /api/session?parentID=<id>&order=desc&limit=100`，过滤 `id == parentID`。
- `ToolStatePayload` 增加 `input: ToolInputPayload?`；`ToolMetadataPayload` 增加 `sessionID: String?`；`ToolInputPayload { description, agent, subagent_type }`。
- `RemoteClient.message(from:)` 仅对 `task` / `subagent` 工具填充三个子代理字段；普通工具不填。

- [ ] 写失败测试：`childSessions` 查询参数与过滤；REST assistant 内容里的 `task`/`subagent` 解出 sessionID/agent/description，普通工具不受影响。
- [ ] 运行确认失败。
- [ ] 实现并重跑通过，提交。

### Task 3: 展示模型与纯函数 Presenter

**Files:**
- Modify: `Feral/Core/Remote/RemoteModels.swift`（或新建 `Feral/Core/Remote/RemoteSubagentPresenter.swift`）
- Test: 新建 `FeralTests/RemoteSubagentPresenterTests.swift`

**Interfaces:**
- `RemoteSubagentPhase { starting, running, waiting, done, failed }`
- `RemoteSubagentCardModel: Identifiable, Equatable, Sendable { id, sessionID, title, detail, agent, phase }`
- `RemoteSubagentBarSummary: Equatable, Sendable { active, waiting }`
- `RemoteSubagentPresenter.card(for:subagentSessions:activeSessionIDs:pendingPermissions:pendingForms:supportsSubagents:)`
- `RemoteSubagentPresenter.cards(tools:subagentSessions:activeSessionIDs:pendingPermissions:pendingForms:supportsSubagents:)`
- `RemoteSubagentPresenter.barSummary(rootSessionID:parentIDs:tools:subagentSessions:activeSessionIDs:pendingPermissions:pendingForms:supportsSubagents:)`

规则：状态优先级 failed → waiting → running(active) → done → starting(无 sessionID 且 running) → running；标题按子会话标题 → capitalized(agent) → 子代理；保持工具顺序；Kimi 返回空；数量条统计当前根后代活跃/等待 + 无 sessionID 的 starting 工具，去重。

- [ ] 写 presenter 分支/标题/Kimi/数量条测试。
- [ ] 运行确认失败。
- [ ] 实现并重跑通过，提交。

### Task 4: RemoteMonitorStore 家族发现、事件路由、转录与错误通道

**Files:**
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`
- Modify: `FeralTests/FakeRemoteAPI.swift`
- Test: 新建 `FeralTests/RemoteSubagentStoreTests.swift`，补充现有 Store 测试

**Interfaces:**
- `RemoteSubagentTranscript { messages, isLoaded, isLoading, error, isUnavailable }`
- `private(set) var subagentSessions: [String: RemoteSession]`
- `private(set) var subagentTranscripts: [String: RemoteSubagentTranscript]`
- `private(set) var connectionGeneration: Int`
- `private(set) var subagentError: String?`
- `func clearSubagentError()`
- `func openSubagent(_ sessionID: String) async`
- `func reloadSubagentTranscript(_ sessionID: String) async`
- `func stopSubagent(_ sessionID: String) async`
- `func subagentCard(parentSessionID: String, toolID: String) -> RemoteSubagentCardModel?`
- `func subagentCards(parentSessionID: String, tools: [RemoteTool]) -> [RemoteSubagentCardModel]`
- `var subagentBarSummary: RemoteSubagentBarSummary`
- `func loadRemoteImage(sessionID: String, messageID: String, imageID: String) async`（保留旧包装）
- `enum RemoteErrorScope { case root, subagent }`，`replyPermission` / `replyForm` / `cancelForm` 增加 `errorScope: RemoteErrorScope = .root`

实现要点：BFS 有界发现并静默失败；工具元数据兜底 `api.session`；`applySessions` 保留子代理 lineage；select/disconnect 清家族并递增 generation；connect 成功递增 connectionGeneration；子代理 SSE 更新独立 transcript；child executionEnded 只重拉该转录；sessionCreated(parentID) 加入当前家族；sessionDeleted 子树墓碑化并清 pending；open/reload 合并最新页并防并发/迟到/不可用；stop 错误走 subagentError。

- [ ] 写 Store 失败测试（发现/兜底/清空/路由/删除/停止/错误隔离/图片/数量条/Kimi 禁用）。
- [ ] 运行确认失败。
- [ ] 实现 Store 并重跑通过，提交。

### Task 5: 子代理卡片、数量条与根会话集成

**Files:**
- Create: `Feral/Features/Remote/RemoteSubagentCard.swift`
- Modify: `Feral/Features/Remote/RemoteTranscriptView.swift`
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`

**Interfaces:**
- `RemoteSubagentCardView(card:onOpen:)`、`RemoteSubagentBarView(summary:)`
- `RemoteTranscriptView` 新增 `supportsSubagentSessions`、`subagentCards`、`onOpenSubagent`；开启时 turn 顶部渲染卡片、从摘要/工具 sheet 过滤子代理工具。
- `RemoteSessionView` 持有 `@State var openedSubagent: RemoteSubagentTarget?`，在 `bottomBanners` 顶部显示数量条，挂 `.sheet(item:)`。

- [ ] 实现卡片/数量条视图与 transcript 过滤/渲染。
- [ ] 在 RemoteSessionView 接入摘要、sheet 和目录回落。
- [ ] 构建通过，提交。

### Task 6: RemoteSubagentSheet 与嵌套下钻

**Files:**
- Create: `Feral/Features/Remote/RemoteSubagentSheet.swift`
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`（如 Task 5 未完成 target/sheet）
- Test: 如有纯逻辑抽到可测函数则补测试

**Interfaces:**
- `RemoteSubagentTarget: Identifiable, Hashable { parentSessionID, toolID, sessionID, fallbackTitle, fallbackDetail, fallbackAgent, fallbackDirectory }`，`id = "\(parentSessionID)/\(toolID)"`
- `RemoteSubagentSheet(store:target:)`

实现：实时 `store.subagentCard(parentSessionID:toolID:)` 取阶段/标题/agent，fallback 字段兜底；头部标题/关闭、停止按钮（仅活跃且未 unavailable）、状态行/agent、unavailable 提示；loading/error+重试/空状态/RemoteTranscriptView；底部过滤当前 sessionID 的权限/表单（非 global），回复传 `errorScope: .subagent`；递归 `.sheet(item:)` 嵌套；`.task(id:)` openSubagent、`.onChange(connectionGeneration)` 重拉、观察 `subagentError` toast 并清除；文件/图片预览按子会话目录和 ID。

- [ ] 实现 sheet 与嵌套下钻。
- [ ] 构建通过，提交。

### Task 7: 收尾与文档

**Files:**
- Modify: `docs/remote-opencode-port-backlog.md`（第 8 项标完成）
- Modify: `README.md`（Computer 能力补子代理进度与下钻）
- Modify: `docs/superpowers/specs/2026-12-15-remote-subagent-progress-design.md`（状态更新）

- [ ] 更新文档。
- [ ] `make generate` 后跑完整测试（`make test` 或针对 FeralTests 的 xcodebuild），修复失败。
- [ ] 复查 diff，确保未触碰无关改动。
