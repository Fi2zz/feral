# 远程 OpenCode Monitor v1 实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 Feral 里加入一条独立的远程通道：配对电脑上的 OpenCode server，查看并继续操作它正在跑的 session；本地聊天和 SwiftData 完全不动。

**Architecture:** 远程功能是一棵独立的 `Remote` 功能树。`RemoteClient` 负责 V2 REST + SSE，`RemoteMonitorStore` 持有单台电脑的全部内存状态，侧栏只放入口和一次性的在线状态探测。本地 `ChatStore` / `RuntimeStore` / `FeralSchema` 不改。

**Tech Stack:** Swift 5 mode, iOS 26, SwiftUI, Observation, Swift Testing, URLSession, MarkdownUI.

**Spec:** `docs/superpowers/specs/2026-12-05-remote-opencode-monitor-design.md`

## Global Constraints

- iOS 26，SwiftUI；严格并发为 minimal，但新类型尽量 `Sendable`。
- 不修改 `FeralSchema`，不新增 `@Model`。
- 远程消息只在内存；token 只存 Keychain。
- 不做后台连接；`scenePhase != .active` 时断开 SSE。
- 远程接口只支持 OpenCode V2，不写旧版兼容。
- 所有面向用户的文案用中文，错误读“无法…/连接失败”等现有风格。
- 测试使用 Swift Testing（`import Testing`、`@Suite`、`@Test`、`#expect`）。
- 不把远程内容写进本地搜索索引或 `KimiChatMessage`。

## Review Focus

- 配对码过期/已用/不可达时，必须给出不同的错误，不能假装连接成功。
- 换网络后重连必须重新选地址，不能死守旧 LAN 地址。
- SSE 断开期间的权限/表单必须重连后补拉，否则根任务会静默卡住。
- 子代理 session 的权限/表单必须归属到根 session 显示。
- 未知或新增的 SSE 事件必须忽略，不能中断事件流或清空现有消息。

---

### Task 1: 远程模型与服务器存储

**Files:**
- Create: `Feral/Core/Remote/RemoteModels.swift`
- Create: `Feral/Core/Remote/RemoteServerStore.swift`
- Test: `FeralTests/RemoteServerStoreTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated struct RemoteServer: Codable, Equatable, Identifiable, Sendable`
    - `init(id: String = UUID().uuidString, name: String, url: String, token: String, alternateURLs: [String] = [])`
    - `var candidateURLs: [String]`（去重、保留顺序）
    - `func choosing(_ url: String) -> RemoteServer`
    - `var displayName: String`
  - `nonisolated struct RemoteServerStore: Sendable`
    - `init(service: String = "com.fi2zz.feral.remote-servers", account: String = "servers")`
    - `func load() throws -> [RemoteServer]`
    - `func save(_ servers: [RemoteServer]) throws`
    - `func upsert(_ server: RemoteServer) throws -> [RemoteServer]`
    - `func remove(id: String) throws -> [RemoteServer]`

- [ ] **Step 1: 写失败测试**

`FeralTests/RemoteServerStoreTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("远程服务器存储", .serialized)
struct RemoteServerStoreTests {
    private let service = "com.fi2zz.feral.remote-servers.test.\(UUID().uuidString)"

    @Test("candidateURLs 去重且保留首选地址")
    func candidateURLsDedupe() {
        let server = RemoteServer(
            name: "Mac", url: "http://192.168.1.2:4096",
            token: "t", alternateURLs: ["http://192.168.1.2:4096/", "http://100.64.0.2:4096"]
        )
        #expect(server.candidateURLs == ["http://192.168.1.2:4096", "http://100.64.0.2:4096"])
    }

    @Test("Keychain 往返、upsert 与删除")
    func keychainRoundTrip() throws {
        let store = RemoteServerStore(service: service)
        defer { try? KeychainStore.delete(service: service, account: "servers") }
        let first = RemoteServer(name: "A", url: "http://a:4096", token: "ta")
        try store.save([first])
        #expect(try store.load() == [first])

        var renamed = first
        renamed.name = "B"
        #expect(try store.upsert(renamed).map(\.name) == ["B"])
        #expect(try store.remove(id: first.id).isEmpty)
    }
}
```

- [ ] **Step 2: 运行测试，确认失败**

Run: `xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/RemoteServerStoreTests`
Expected: 编译失败，`RemoteServer` / `RemoteServerStore` 未定义。

- [ ] **Step 3: 实现模型与存储**

`RemoteModels.swift` 先放 `RemoteServer`；`RemoteServerStore` 用 `KeychainStore` 读写 JSON：

```swift
nonisolated struct RemoteServerStore: Sendable {
    let service: String
    let account: String
    func load() throws -> [RemoteServer] { ... }
    func save(_ servers: [RemoteServer]) throws { ... }
    func upsert(_ server: RemoteServer) throws -> [RemoteServer] { ... }
    func remove(id: String) throws -> [RemoteServer] { ... }
}
```

`candidateURLs` 用 `URLComponents` 归一化：scheme/host 小写、去掉尾部 `/`、按 origin 去重。

- [ ] **Step 4: 运行测试，确认通过**

Run: 同 Step 2。
Expected: 2 tests passed。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteServerStore.swift FeralTests/RemoteServerStoreTests.swift
git commit -m "feat: add remote server models and keychain store"
```

---

### Task 2: 配对码解析

**Files:**
- Create: `Feral/Core/Remote/OpenCodePairingLink.swift`
- Test: `FeralTests/OpenCodePairingLinkTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated struct OpenCodePairingLink: Equatable, Sendable`
    - `var origin: String`, `var code: String`, `var alternateOrigins: [String]`, `var name: String?`
    - `var candidateOrigins: [String]`
    - `var redeemOrigins: [String]`
    - `var isLoopback: Bool`
    - `static func decode(_ text: String) -> OpenCodePairingLink?`
    - `static func isPairPage(_ text: String) -> Bool`
    - `static func isPairingScheme(_ text: String) -> Bool`
    - `static func isPairingHTTPPath(_ text: String) -> Bool`

- [ ] **Step 1: 写失败测试**

覆盖四种形态、坏地址、loopback 过滤、code 字符校验。至少：

```swift
@Test("JSON 配对码")
func decodesJSON() {
    let link = OpenCodePairingLink.decode(#"{"code":"abc-_1","urls":["http://192.168.1.2:4096","http://100.64.0.2:4096"],"name":"Mac"}"#)
    #expect(link?.code == "abc-_1")
    #expect(link?.candidateOrigins.count == 2)
    #expect(link?.name == "Mac")
}

@Test("pair 页面 base64url")
func decodesPairPage() { ... }

@Test("deep link 与 /auth/connect 直链")
func decodesDeepLinkAndDirect() { ... }

@Test("loopback 只在没有其他地址时保留")
func filtersLoopback() { ... }
```

- [ ] **Step 2: 运行测试，确认失败**

Run: `... -only-testing:FeralTests/OpenCodePairingLinkTests`
Expected: 编译失败。

- [ ] **Step 3: 实现解析**

从 vendored 参考实现移植并删掉不需要的部分：
`opencode/opencode-mobile/ios/OpenCode/Server/OpenCodePairingLink.swift`
保留 JSON、`https://opencode.ai/pair#<base64url>`、`opencode(-ios)://pair|connect`、`/auth/connect/<code>`；拒绝带 user/password/query/fragment 的地址；code 只允许字母数字 `-` `_`。

- [ ] **Step 4: 运行测试，确认通过**

Run: 同 Step 2。
Expected: 全部通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/OpenCodePairingLink.swift FeralTests/OpenCodePairingLinkTests.swift
git commit -m "feat: parse opencode pairing links"
```

---

### Task 3: RemoteClient REST、配对兑换、地址探测

**Files:**
- Create: `Feral/Core/Remote/RemoteClient.swift`
- Create: `FeralTests/MockRemoteServer.swift`
- Test: `FeralTests/RemoteClientTests.swift`

**Interfaces:**
- Produces:
  - `protocol RemoteAPI: Sendable`，方法见下方
  - `struct RemoteClient: RemoteAPI`，`init(session: URLSession = RemoteClient.makeSession())`
  - `struct RemoteServerInfo: Decodable, Equatable, Sendable { var version: String; var pid: Int; var urls: [String]? }`
  - `struct RemoteSession: Equatable, Identifiable, Sendable { ... }`
  - `enum RemoteError: LocalizedError { case message(String, statusCode: Int?); ... }`

`RemoteAPI` 方法：

```swift
func info(server: RemoteServer, url: String) async throws -> RemoteServerInfo
func redeemPairing(_ link: OpenCodePairingLink) async throws -> RemoteServer
func sessions(server: RemoteServer) async throws -> [RemoteSession]
func session(server: RemoteServer, id: String) async throws -> RemoteSession
func activeSessionIDs(server: RemoteServer) async throws -> Set<String>
func messages(server: RemoteServer, sessionID: String) async throws -> [RemoteMessage]
func inbox(server: RemoteServer, sessionID: String) async throws -> [RemoteInboxItem]
func cancelInbox(server: RemoteServer, sessionID: String, inputID: String) async throws
func prompt(server: RemoteServer, sessionID: String, text: String, delivery: RemoteDelivery?) async throws
func interrupt(server: RemoteServer, sessionID: String) async throws
func markViewed(server: RemoteServer, sessionID: String, idle: Int64) async throws
func pendingRequests(server: RemoteServer, directory: String) async throws -> RemotePendingRequests
func replyPermission(server: RemoteServer, sessionID: String, requestID: String, decision: RemotePermissionDecision, message: String?) async throws
func replyForm(server: RemoteServer, sessionID: String, formID: String, answer: [String: RemoteFormValue]) async throws
func cancelForm(server: RemoteServer, sessionID: String, formID: String) async throws
func events(server: RemoteServer) -> AsyncThrowingStream<RemoteEvent, Error>
```

- [ ] **Step 1: 写 MockRemoteServer 与失败测试**

`MockRemoteServer` 用 `URLProtocol`，支持按路径返回 JSON、记录请求、模拟 401/404、模拟网络错误。测试：

```swift
@Test("配对：两个地址并发，第一个 200 胜出")
func redeemsFirstReachable() async throws { ... }

@Test("配对码 401 / 404 / 全部失败给不同错误")
func redemptionErrors() async throws { ... }

@Test("请求带 Basic opencode:token 和 UA")
func sendsAuthHeaders() async throws { ... }

@Test("session 列表解出 working / unread 所需字段")
func decodesSessions() async throws { ... }
```

- [ ] **Step 2: 运行测试，确认失败**

Run: `... -only-testing:FeralTests/RemoteClientTests`
Expected: 编译失败。

- [ ] **Step 3: 实现 RemoteClient**

- `makeSession()` 用 ephemeral 配置，禁用 cookie/cache。
- 每个请求带 `Authorization: Basic base64("opencode:\(token)")`、`Accept: application/json`、`User-Agent: Feral/0.1.0`。
- 请求不跟随重定向：`URLSessionTaskDelegate` 的 `willPerformHTTPRedirection` 返回 nil。
- `redeemPairing`：对 `link.redeemOrigins` 并发 `GET /auth/connect/{code}`，15 秒、不重试；成功后用 `{token, device.name}` 建 `RemoteServer`，再 `GET /api/info` 合并 `urls`。
- `info(server:url:)` 3.5 秒超时，校验 `version` 非空；token 非空时视为同一台 server。
- `sessions` 请求 `GET /api/session?limit=50&parentID=null&archived=false&order=desc`，解 `{data:[...]}`。
- `activeSessionIDs` 请求 `GET /api/session/active`，解 `{data:{id:{...}}}` 的 key。
- `messages` 请求 `GET /api/session/{id}/message`，解 `{data:[...]}`。
- `pendingRequests` 同时请求 `/api/permission/request?location[directory]=…` 和 `/api/form?location[directory]=…`，60 秒超时。
- 其余写请求按 spec 的方法和 body。

- [ ] **Step 4: 运行测试，确认通过**

Run: 同 Step 2。
Expected: 全部通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteClient.swift FeralTests/MockRemoteServer.swift FeralTests/RemoteClientTests.swift
git commit -m "feat: add remote opencode api client"
```

---

### Task 4: SSE 事件解码与事件流

**Files:**
- Create: `Feral/Core/Remote/RemoteEvent.swift`
- Modify: `Feral/Core/Remote/RemoteClient.swift`
- Test: `FeralTests/RemoteEventTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated enum RemoteEvent: Equatable, Sendable`，包含：
    - `.connected`
    - `.executionStarted(sessionID:)` / `.executionEnded(sessionID:)`
    - `.textDelta(sessionID:messageID:ordinal:delta:)`
    - `.reasoningDelta(sessionID:messageID:ordinal:delta:)`
    - `.tool(sessionID:messageID:ordinal:update:)`
    - `.permissionAsked(RemotePermissionRequest)` / `.permissionReplied(sessionID:requestID:)`
    - `.formCreated(RemoteFormRequest)` / `.formReplied(sessionID:formID:)` / `.formCancelled(sessionID:formID:)`
    - `.inboxEnqueued(RemoteInboxItem)` / `.inboxDelivered(sessionID:inputID:)` / `.inboxCancelled(sessionID:inputID:)` / `.inboxDeliveryChanged(sessionID:inputID:delivery:)`
    - `.sessionCreated` / `.sessionForked` / `.sessionDeleted` / `.sessionRenamed` / `.sessionMoved` / `.sessionArchived` / `.sessionUnarchived` / `.sessionViewed`
    - `.ignored`
  - `nonisolated enum RemoteEventDecoder { static func decode(_ data: Data) -> RemoteEvent? }`
  - `RemoteClient.events(server:)` 返回 `AsyncThrowingStream<RemoteEvent, Error>`。

- [ ] **Step 1: 写失败测试**

用真实形态的 SSE 帧覆盖 text、reasoning、tool、execution、permission、form、inbox、session 事件；未知类型返回 `.ignored`；`_tag` 失败帧抛错。至少：

```swift
@Test("text delta")
func decodesTextDelta() {
    let event = RemoteEventDecoder.decode(frame(
        #"{"type":"session.text.delta","data":{"sessionID":"s","assistantMessageID":"m","ordinal":0,"delta":"你好"}}"#
    ))
    #expect(event == .textDelta(sessionID: "s", messageID: "m", ordinal: 0, delta: "你好"))
}
```

- [ ] **Step 2: 运行测试，确认失败**

Run: `... -only-testing:FeralTests/RemoteEventTests`
Expected: 编译失败。

- [ ] **Step 3: 实现解码与事件流**

参考 `opencode/opencode-mobile/ios/OpenCode/Server/OpenCodeClient+Events.swift` 的 `handledTypes` 和 `Payload` 字段。`events` 用 `URLSession.bytes(for:)`，按行收集 `data: `，空行分帧；跳过 `:` 注释；`_tag` 帧抛 `RemoteError`。取消任务时结束流。

- [ ] **Step 4: 运行测试，确认通过**

Run: 同 Step 2。
Expected: 全部通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteEvent.swift Feral/Core/Remote/RemoteClient.swift FeralTests/RemoteEventTests.swift
git commit -m "feat: decode remote opencode event stream"
```

---

### Task 5: 侧栏电脑状态

**Files:**
- Create: `Feral/Core/Remote/RemoteComputerStatusStore.swift`
- Test: `FeralTests/RemoteComputerStatusStoreTests.swift`

**Interfaces:**
- Produces:
  - `@MainActor @Observable final class RemoteComputerStatusStore`
    - `struct Status: Equatable { var isOnline: Bool; var runningCount: Int; var checkedAt: Date }`
    - `private(set) var statuses: [String: Status]`
    - `func refresh(servers: [RemoteServer]) async`

- [ ] **Step 1: 写失败测试**

用 `FakeRemoteAPI` 注入：两台电脑，一台在线 2 个运行中，一台失败；断言失败只影响自己。

- [ ] **Step 2: 运行测试，确认失败**

Run: `... -only-testing:FeralTests/RemoteComputerStatusStoreTests`
Expected: 编译失败。

- [ ] **Step 3: 实现**

对每台电脑并发 `info` + `activeSessionIDs`；两个都成功才在线；`runningCount = active.count`；失败写离线。所有请求 3.5 秒超时由 client 保证。`refresh` 不保留后台任务。

- [ ] **Step 4: 运行测试，确认通过**

Run: 同 Step 2。
Expected: 通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteComputerStatusStore.swift FeralTests/RemoteComputerStatusStoreTests.swift
git commit -m "feat: probe remote computer status for sidebar"
```

---

### Task 6: RemoteMonitorStore 连接、列表、实时事件、详情基线

**Files:**
- Create: `Feral/Core/Remote/RemoteMonitorStore.swift`
- Test: `FeralTests/RemoteMonitorStoreTests.swift`

**Interfaces:**
- Produces:
  - `@MainActor @Observable final class RemoteMonitorStore`
    - `enum Phase: Equatable { case idle, connecting, connected, disconnected(String), unauthorized }`
    - `init(server: RemoteServer, api: any RemoteAPI = RemoteClient(), serverStore: RemoteServerStore = .init())`
    - `func connect() async`
    - `func disconnect()`
    - `func refresh() async`
    - `func select(_ sessionID: String) async`
    - 只读状态：`phase`、`server`、`sessions`、`activeSessionIDs`、`messages`、`selectedSessionID`、`selectedSession`、`isSelectedSessionWorking`

- [ ] **Step 1: 写失败测试**

用 `FakeRemoteAPI`：
- `connect` 并行探测多个候选地址，选第一个成功。
- 连接后加载 sessions + active；phase 变 `.connected`。
- `textDelta` 事件追加到对应消息；`executionStarted/Ended` 更新 active。
- `sessionRenamed` / `sessionDeleted` 更新列表；活动事件把会话排到最前。
- SSE 断开进入 `.disconnected`，重连重新探测地址（断言 `info` 被再次调用）。

- [ ] **Step 2: 运行测试，确认失败**

Run: `... -only-testing:FeralTests/RemoteMonitorStoreTests`
Expected: 编译失败。

- [ ] **Step 3: 实现**

- `connect`：`phase = .connecting`；用 task group 对 `server.candidateURLs` 调 `api.info`，第一个成功者写回 `server.url`；并行拉 sessions/active；phase `.connected`；启动事件 task。
- `refresh`：重新拉 sessions/active；如果有选中 session，重拉 messages、inbox、pending（pending 在 Task 8 接入）。
- `handle(event:)`：按 Task 4 的 enum 更新状态；未知 `.ignored` 忽略。
- `disconnect`：取消所有 task，phase `.idle`。
- 自动重连：1/2/4/8/15 秒，每次重连都重新探测地址；手动 `retry()` 立即重连。
- 不在 `RemoteMonitorStore` 里做 SwiftData 或本地聊天读写。

- [ ] **Step 4: 运行测试，确认通过**

Run: 同 Step 2。
Expected: 通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteMonitorStore.swift FeralTests/RemoteMonitorStoreTests.swift
git commit -m "feat: add remote monitor store with live sessions"
```

---

### Task 7: 发送、插话、排队、停止、阅读回执

**Files:**
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`
- Test: `FeralTests/RemoteMonitorStoreTests.swift`

**Interfaces:**
- Produces:
  - `func send(_ text: String, delivery: RemoteDelivery?) async`
  - `func stop() async`
  - `func cancelInbox(_ inputID: String) async`
  - `func markViewedIfNeeded() async`
  - `private(set) var inbox: [RemoteInboxItem]`
  - `private(set) var sendError: String?`

- [ ] **Step 1: 写失败测试**

- 空闲发送：`prompt(delivery: nil)`，插入 pending 气泡，收到同 ID 事件后替换。
- 运行中发送：`delivery == .steer` / `.queue` 按调用方传入。
- 停止：调用 `interrupt`。
- `inboxEnqueued` / `delivered` / `cancelled` 更新列表；`cancelInbox` 调 DELETE。
- 阅读回执：打开 session 时 `viewed < idle` 才调用 `markViewed`；`sessionViewed` 更新本地。

- [ ] **Step 2: 运行测试，确认失败**

Run: `... -only-testing:FeralTests/RemoteMonitorStoreTests`
Expected: 新增用例失败。

- [ ] **Step 3: 实现**

发送前生成客户端 message ID；插入 `RemoteMessage` pending，`status = .sending`；失败标 `.failed` 并保留文本。发送成功不重复追加。`markViewedIfNeeded` 只在选中会话可见时调用，水位前进才写。

- [ ] **Step 4: 运行测试，确认通过**

Run: 同 Step 2。
Expected: 通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteMonitorStore.swift FeralTests/RemoteMonitorStoreTests.swift
git commit -m "feat: send, steer, queue, stop, and mark viewed"
```

---

### Task 8: 权限、表单与子代理归属

**Files:**
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`
- Test: `FeralTests/RemoteMonitorStoreTests.swift`

**Interfaces:**
- Produces:
  - `private(set) var pendingPermissions: [RemotePermissionRequest]`
  - `private(set) var pendingForms: [RemoteFormRequest]`
  - `func replyPermission(_ request: RemotePermissionRequest, decision: RemotePermissionDecision) async`
  - `func replyForm(_ form: RemoteFormRequest, answer: [String: RemoteFormValue]) async`
  - `func cancelForm(_ form: RemoteFormRequest) async`
  - `func rootSessionID(for sessionID: String) async -> String?`

- [ ] **Step 1: 写失败测试**

- 打开根 session 后拉当前目录权限/表单。
- 子代理 `sessionID` 的权限请求归到根 session。
- 未知 lineage 用 `session(id:)` 补一次并缓存。
- 409 回复后刷新快照并提示“已在别处处理”。
- 断线重连后重新拉快照（断言 `pendingRequests` 被再次调用）。

- [ ] **Step 2: 运行测试，确认失败**

Run: 同 Step 2。
Expected: 新增用例失败。

- [ ] **Step 3: 实现**

维护 `parentIDs: [String: String?]`；收到 pending request 时若未知，调 `session(id:)` 找到根；只保留根等于当前根 session 的请求（`global` 表单保留）。回复成功/409 后重拉。连接/重连/回前台都重拉当前目录。

- [ ] **Step 4: 运行测试，确认通过**

Run: 同 Step 2。
Expected: 通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteMonitorStore.swift FeralTests/RemoteMonitorStoreTests.swift
git commit -m "feat: show and answer remote permissions and forms"
```

---

### Task 9: 侧栏入口、配对页、远程会话列表

**Files:**
- Create: `Feral/Features/Remote/RemoteComputerSection.swift`
- Create: `Feral/Features/Remote/RemotePairingView.swift`
- Create: `Feral/Features/Remote/RemoteComputerView.swift`
- Create: `Feral/Features/Remote/RemoteSessionListView.swift`
- Create: `Feral/Features/Remote/RemoteConnectionBanner.swift`
- Modify: `Feral/Features/Chat/ConversationListDrawer.swift`
- Modify: `Feral/Features/Chat/ChatView.swift`
- Modify: `project.yml`（`NSCameraUsageDescription`、`NSLocalNetworkUsageDescription`）
- Test: `FeralUITests/RemoteMonitorUITests.swift`

**Interfaces:**
- `ConversationListDrawer` 新增参数：
  - `computers: [RemoteServer]`
  - `computerStatuses: [String: RemoteComputerStatusStore.Status]`
  - `onOpenComputer: (RemoteServer) -> Void`
  - `onAddComputer: () -> Void`
  - `onRemoveComputer: (RemoteServer) -> Void`
  - `onDrawerAppeared: () -> Void`
- `RemoteComputerSection` 负责「电脑」区的行和「添加电脑」。
- `RemotePairingView`：扫码（VisionKit `DataScannerViewController`）+ 粘贴 + 手动地址；成功后用 `RemoteServerStore.upsert` 保存并回调。
- `RemoteComputerView`：持有 `RemoteMonitorStore`，`.task { await store.connect() }`，`.onDisappear { store.disconnect() }`，`scenePhase` 变化时断开/重连。
- `RemoteSessionListView`：list + pull to refresh + 连接横幅。

- [ ] **Step 1: 写 UI 测试**

```swift
import XCTest

final class RemoteMonitorUITests: XCTestCase {
    func testSidebarShowsComputersSection() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["历史会话"].tap()
        XCTAssertTrue(app.staticTexts["电脑"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["添加电脑"].exists)
    }
}
```

- [ ] **Step 2: 运行测试，确认失败**

Run: `... -only-testing:FeralUITests/RemoteMonitorUITests`
Expected: 找不到「电脑」。

- [ ] **Step 3: 实现 UI 与侧栏接线**

`ChatView` 增加 `@State private var computers`、`@State private var openedComputer: RemoteServer?`、`@State private var isPairing = false`、`@State private var statusStore = RemoteComputerStatusStore()`；`.fullScreenCover(item:)` 打开 `RemoteComputerView`；`.fullScreenCover(isPresented:)` 打开配对页。`ConversationListDrawer` 顶部加 `Section("电脑")`，`onAppear` 调 `onDrawerAppeared`。

- [ ] **Step 4: 生成工程并运行测试**

Run: `make generate && ... -only-testing:FeralUITests/RemoteMonitorUITests`
Expected: 通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Remote Feral/Features/Chat/ConversationListDrawer.swift Feral/Features/Chat/ChatView.swift project.yml FeralUITests/RemoteMonitorUITests.swift
git commit -m "feat: add remote computers to sidebar and pairing flow"
```

---

### Task 10: 会话详情、输入框、权限/表单卡

**Files:**
- Create: `Feral/Features/Remote/RemoteSessionView.swift`
- Create: `Feral/Features/Remote/RemoteTranscriptView.swift`
- Create: `Feral/Features/Remote/RemoteComposer.swift`
- Create: `Feral/Features/Remote/RemoteRequestCards.swift`
- Create: `Feral/Features/Remote/RemoteInboxRows.swift`
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift`

**Interfaces:**
- `RemoteSessionView(store: RemoteMonitorStore, session: RemoteSession)`
- `RemoteTranscriptView(messages: [RemoteMessage], isWorking: Bool)`
- `RemoteComposer(text: Binding<String>, isWorking: Bool, onSend: (RemoteDelivery?) -> Void, onStop: () -> Void)`

- [ ] **Step 1: 实现详情页**

`ScrollViewReader` + `LazyVStack`；助手消息用 `Markdown(...).markdownTheme(FeralMarkdownTheme.theme)`；用户气泡复用现有 accent 样式；工具行显示名称/状态/可展开输出；顶部显示 working 和停止。

- [ ] **Step 2: 实现输入框**

输入框在底部；空闲时发送；运行中发送键旁菜单「插话 / 排队」；运行中显示停止键。文本为空禁用。44pt 点击区域。

- [ ] **Step 3: 实现请求卡与排队行**

权限卡三按钮；表单卡按字段类型渲染 string/number/integer/boolean/multiselect；提交/取消；409 显示“已在别处处理”。排队行显示「插话中 / 排队中」和取消。

- [ ] **Step 4: 构建验证**

Run: `make build`
Expected: 编译通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Remote
git commit -m "feat: add remote session detail and composer"
```

---

### Task 11: 全量测试与真实联调

**Files:**
- 无新增文件。

- [ ] **Step 1: 跑单元测试**

Run: `make test`
Expected: 所有 `FeralTests` 通过。

- [ ] **Step 2: 跑 UI 冒烟**

Run: `... -only-testing:FeralUITests/RemoteMonitorUITests`
Expected: 通过。

- [ ] **Step 3: 真实联调**

1. 电脑上运行 `opencode pair --remote`。
2. 手机/模拟器打开 Feral，侧栏「添加电脑」，扫码或粘贴。
3. 打开电脑上的一个正在跑的 session，确认能看到输出、发送插话、批准权限、停止。
4. 切到飞行模式再恢复，确认重连并重新拉取权限/表单。
5. 确认本地会话列表、搜索、SwiftData 数据不变。

- [ ] **Step 4: 提交**

```bash
git add -A
git commit -m "test: verify remote opencode monitor end to end"
```
