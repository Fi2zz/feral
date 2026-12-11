# Kimi Code 官方 Remote Control 接入实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让 Feral 通过 Kimi 官方 Remote Control relay 驱动电脑上的 Kimi Code，复用现有 Computer 面板的全部能力。

**Architecture:** 新增 `KimiAuthStore`（OAuth 设备码 + Keychain）与 `KimiClient`/`KimiLive`（KAP REST + WS），实现现有 `RemoteAPI`；`RemoteMonitorStore` 与所有 Remote 视图保持 provider 无关，只按 `RemoteCapabilities` 隐藏 Kimi 没有的能力。

**Tech Stack:** Swift 5 / SwiftUI / Observation / Swift Testing / URLSession / URLSessionWebSocketTask / ASWebAuthenticationSession。

**Spec:** `docs/superpowers/specs/2026-12-09-kimi-code-relay-design.md`

## Global Constraints

- 只支持 **KAP 1.0 / Kimi Code 2.7+**；更低版本给「请升级 Kimi Code」错误，不做旧协议回退。
- 只走 `https://code-rc.kimi.com` 与 `https://auth.kimi.com`；全部 HTTPS/WSS，不改 `Info.plist` / ATS。
- relay 鉴权只用 `Authorization: Bearer <refresh_token>`；**禁止**使用 `Sec-WebSocket-Protocol` 传递 token（relay 会回显整段 token）。
- 只支持一个 Kimi 账号；不做 API Key、无会员、自建 relay、本地 `kimi web` 直连。
- 服务端上限：单请求约 10 MiB / 30 秒；超限原样报错，不截断。
- token 只进 Keychain，不写 UserDefaults、不打印日志；refresh token 轮换必须立即写回。
- Kimi 没有的能力不模拟：未读/Catch Up、Agent 切换、MCP 开关、斜杠命令、全文搜索、成本、Shell 历史一律隐藏。
- iOS 26；沿用 Swift 5 语言模式；网络层 actor/`@unchecked Sendable`，UI 用 `@Observable`/`@MainActor`。
- 每个任务结束必须 `git commit`，提交信息用 conventional commits。

## Review Focus

- refresh token 轮换后没有写回 Keychain，下一次请求把用户登出。Task 4 的测试必须覆盖。
- relay 的三种失败（设备离线 404、鉴权 401、普通 404）混为一谈，导致误登出或无限重试。Task 5 的 `KimiError` 测试必须覆盖。
- 打开会话时 WS 快照与 REST 历史合并，丢掉更早的消息或产生重复。Task 2 的 store 测试必须覆盖。
- 历史 `RemoteImage.data` 为 nil（只带 ref）时，旧 outbox 解码、缩略图、预览、发送任一路径崩溃。Task 3 的测试必须覆盖。
- Kimi 提问的「其他 / 多选 + 其他」应答 JSON 形状错误，服务端静默拒绝。Task 10 的测试必须覆盖。
- 漏回 `pong` 或重连后不重新订阅，实时流悄悄断掉。Task 8 的测试必须覆盖。

---

### Task 1: Provider、Server 迁移与 Capabilities

**Files:**
- Modify: `Feral/Core/Remote/RemoteModels.swift`
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift:16-85`
- Test: `FeralTests/RemoteProviderMigrationTests.swift`
- Test: `FeralTests/RemoteServerStoreTests.swift`

**Interfaces:**
- Consumes: 现有 `RemoteServer` / `RemoteServerStore` / `KeychainStore`。
- Produces:
  ```swift
  enum RemoteProvider: String, Codable, Sendable { case opencode; case kimiCode = "kimi-code" }

  struct RemoteCapabilities: Equatable, Sendable {
      var readReceipts: Bool
      var agentSwitching: Bool
      var mcpToggle: Bool
      var globalTextSearch: Bool
      static let openCode: RemoteCapabilities
      static let kimiCode: RemoteCapabilities
      static func forProvider(_ provider: RemoteProvider) -> RemoteCapabilities
  }

  // RemoteServer 新增
  var provider: RemoteProvider   // 默认 .opencode
  var deviceID: String?          // Kimi 必填

  // RemoteMonitorStore 新增
  let capabilities: RemoteCapabilities
  ```

- [ ] **Step 1: 写失败的迁移测试**

```swift
@Test("旧钥匙串 JSON 没有 provider 时按 OpenCode 解码")
func legacyServerDecodesAsOpenCode() throws {
    let json = #"{"id":"s1","name":"Mac","url":"http://a:4096","token":"t","alternateURLs":[]}"#
    let server = try JSONDecoder().decode(RemoteServer.self, from: Data(json.utf8))
    #expect(server.provider == .opencode)
    #expect(server.deviceID == nil)
}

@Test("Kimi server 往返保留 provider 与 deviceID")
func kimiServerRoundTrip() throws {
    let server = RemoteServer(name: "Mac", url: "https://code-rc.kimi.com",
                              token: "", provider: .kimiCode, deviceID: "dev-1")
    let decoded = try JSONDecoder().decode(RemoteServer.self, from: JSONEncoder().encode(server))
    #expect(decoded == server)
    #expect(decoded.id == server.id)
}

@Test("两类 provider 的能力开关固定")
func capabilitiesByProvider() {
    #expect(RemoteCapabilities.forProvider(.opencode) == .openCode)
    let kimi = RemoteCapabilities.forProvider(.kimiCode)
    #expect(!kimi.readReceipts && !kimi.agentSwitching && !kimi.mcpToggle && !kimi.globalTextSearch)
}

@Test("Kimi server 不依赖 urls 也能识别")
func kimiIdentifiesWithoutURLs() {
    let server = RemoteServer(name: "Mac", url: "https://code-rc.kimi.com",
                              token: "", provider: .kimiCode, deviceID: "dev-1")
    #expect(RemoteServerInfo(version: "2.9.1", pid: nil, urls: nil).identifies(server))
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/RemoteProviderMigrationTests`
Expected: 编译失败，提示没有 `provider` / `deviceID`。

- [ ] **Step 3: 实现模型与迁移**

在 `RemoteModels.swift` 增加 `RemoteProvider`、`RemoteCapabilities`；给 `RemoteServer` 加 `provider`/`deviceID` 和自定义 `init(from:)`（`decodeIfPresent`，缺省 `.opencode` / `nil`）；`init` 增加两个带默认值的参数，旧调用点不改。`RemoteServerInfo.identifies` 对 `.kimiCode` 直接返回 true。`RemoteMonitorStore.init` 计算 `capabilities = .forProvider(server.provider)`。

- [ ] **Step 4: 跑测试**

Run 同上。Expected: PASS；再跑 `FeralTests/RemoteServerStoreTests` 确认旧用例通过。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteMonitorStore.swift FeralTests
git commit -m "feat(remote): add provider and capabilities to remote servers"
```

---

### Task 2: 事件快照、游标与工具输入

**Files:**
- Modify: `Feral/Core/Remote/RemoteEvent.swift`
- Modify: `Feral/Core/Remote/RemoteClient.swift`（协议默认实现）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（handle / loadDetail / merge）
- Modify: `Feral/Features/Remote/RemoteTranscriptView.swift:214-236`
- Test: `FeralTests/RemoteEventTests.swift`
- Test: `FeralTests/RemoteMonitorStoreTests.swift`

**Interfaces:**
- Produces:
  ```swift
  case tool(sessionID: String, messageID: String, toolID: String,
            name: String?, status: RemoteTool.Status, output: String?, input: String?)
  case snapshot(sessionID: String, messages: [RemoteMessage], hasMore: Bool)
  case contextUsage(RemoteContextUsage)
  case tasks(sessionID: String, shells: [RemoteShell], jobs: [RemoteJob])
  case agentState(sessionID: String, model: String?, thinking: String?, permissionMode: String?)

  protocol RemoteAPI {
      var cursorIsNumericOrdinal: Bool { get }   // 默认 false
  }

  enum RemoteCursor {
      /// numeric 时按 Int 比较，否则保留第一个非 nil 值。
      static func min(_ current: String?, _ next: String?, numeric: Bool) -> String?
  }
  ```
- 合并契约：REST 是游标来源；快照对重叠 id 权威、不删更早；游标只后退；`hasMore == false` 清空。

- [ ] **Step 1: 写失败的 store 合并测试**

用 `FakeRemoteAPI` 构造 store；不经过网络，直接 `store.handle(.snapshot(...))` 两次：

1. 第一次快照 `[old1, old2, new]`；
2. 第二次快照 `[new, next]`（`hasMore: false`）。

断言：`old1/old2` 仍在最前、`new` 只出现一次、`next` 在最后、`earlierMessagesCursor == nil`。
另测 `RemoteCursor.min("5", "9", numeric: true) == "5"`、`RemoteCursor.min(nil, "9", numeric: true) == "9"`、`RemoteCursor.min("cursorA", nil, numeric: false) == "cursorA"`。

- [ ] **Step 2: 跑测试确认失败**

Run: `... -only-testing:FeralTests/RemoteMonitorStoreTests`
Expected: 编译失败，没有 `.snapshot`。

- [ ] **Step 3: 实现事件与 store 合并**

新增 case；`.tool` 加 `input`。store 的 `handle` 处理 `.snapshot`（复用 `mergeDetail`）、`.contextUsage`、`.tasks`、`.agentState`（写回 `sessions[index].model`）。`loadDetail` 只在 `api.cursorIsNumericOrdinal` 时用数字 `min` 规则，否则保持现状。`RemoteTranscriptView` 展开区在 output 上方显示 `input`。

- [ ] **Step 4: 跑测试**

Run 同上 + `FeralTests/RemoteEventTests`。Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/RemoteEvent.swift Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteMonitorStore.swift Feral/Features/Remote/RemoteTranscriptView.swift FeralTests
git commit -m "feat(remote): handle transcript snapshots and tool input"
```

---

### Task 3: 历史图片懒加载模型

**Files:**
- Modify: `Feral/Core/Remote/RemoteModels.swift`（`RemoteImage`, `RemoteImageRef`）
- Modify: `Feral/Core/Remote/RemoteClient.swift:46`（`media` 协议）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`loadRemoteImage` + LRU）
- Modify: `Feral/Features/Remote/RemoteTranscriptView.swift:278-345`
- Modify: `FeralTests/FakeRemoteAPI.swift`（`media`）
- Test: `FeralTests/RemoteImageTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct RemoteImageRef: Codable, Equatable, Sendable {
      var sessionID: String
      var fileID: String
      var mime: String
      var name: String?
  }

  struct RemoteImage: Codable, Equatable, Identifiable, Sendable {
      var id: String
      var data: Data?                 // 发送/已加载时有值
      var mime: String
      var name: String?
      var remote: RemoteImageRef?     // 历史消息只有 ref
      init(id: String, data: Data, mime: String, name: String? = nil)
      init(id: String, remote: RemoteImageRef)
  }

  protocol RemoteAPI {
      func media(server: RemoteServer, sessionID: String, fileID: String) async throws -> Data
  }

  // RemoteMonitorStore
  func loadRemoteImage(messageID: String, imageID: String) async
  ```
- `RemoteImage.data` 变可选后，`UIImage(data:)` 与 base64 编码都要先解包；旧 outbox JSON（data 必有）必须照常解码。

- [ ] **Step 1: 写失败的模型测试**

```swift
@Test("旧 outbox 里的 RemoteImage 仍能解码")
func legacyImageDecodes() throws {
    let json = #"{"id":"i1","data":"AQID","mime":"image/jpeg","name":null}"#
    let image = try JSONDecoder().decode(RemoteImage.self, from: Data(json.utf8))
    #expect(image.data != nil)
    #expect(image.remote == nil)
}

@Test("只有 ref 的图片可编解码且 data 为空")
func refOnlyImageRoundTrip() throws {
    let ref = RemoteImageRef(sessionID: "s", fileID: "f", mime: "image/png", name: nil)
    let image = RemoteImage(id: "i2", remote: ref)
    let decoded = try JSONDecoder().decode(RemoteImage.self, from: JSONEncoder().encode(image))
    #expect(decoded.data == nil)
    #expect(decoded.remote == ref)
}
```

- [ ] **Step 2: 跑测试确认失败**（缺字段/编译错误）

- [ ] **Step 3: 实现模型、`media` 与 store 缓存**

`loadRemoteImage` 找到消息里的 image ref，调用 `api.media`，写回 `messages`，存入 `[String: Data]` LRU（上限 32 MB，超限丢最旧）；缩略图与预览在 `data == nil` 时显示 chip/占位，点击触发加载。OpenCode 的 `media` 默认抛不支持（它没有 ref）。

- [ ] **Step 4: 跑测试**（RemoteImageTests + 现有 Remote 用例）

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote Feral/Features/Remote/RemoteTranscriptView.swift FeralTests
git commit -m "feat(remote): lazy-load historical images by reference"
```

---

### Task 4: OAuth 凭证与刷新

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiAuthStore.swift`
- Create: `Feral/Core/Remote/Kimi/KimiError.swift`
- Test: `FeralTests/KimiAuthTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct KimiCredential: Codable, Equatable, Sendable {
      var refreshToken: String
      var accessToken: String
      var expiresAt: Date
      var tokenType: String?
  }

  protocol KimiCredentialStore: Sendable {
      func load() throws -> KimiCredential?
      func save(_ credential: KimiCredential) throws
      func clear() throws
  }

  struct KeychainKimiCredentialStore: KimiCredentialStore {
      init(service: String = "com.fi2zz.feral.kimi-code", account: String = "credential")
  }

  struct KimiDeviceAuthorization: Equatable, Sendable {
      var deviceCode: String
      var userCode: String
      var verificationURL: URL
      var interval: TimeInterval
      var expiresAt: Date
  }

  enum KimiPollResult: Equatable, Sendable {
      case pending, slowDown, denied, expired
      case authorized(KimiCredential)
  }

  protocol KimiAuthHTTP: Sendable {
      func postForm(path: String, fields: [String: String],
                    headers: [String: String], allowErrorStatus: Bool) async throws -> Data
  }

  actor KimiAuthStore {
      static let shared: KimiAuthStore
      init(http: any KimiAuthHTTP = URLSessionKimiAuthHTTP(),
           credentials: any KimiCredentialStore = KeychainKimiCredentialStore(),
           deviceID: String = KimiDeviceIdentity.current,
           now: @escaping @Sendable () -> Date = Date.init)
      var isLoggedIn: Bool { get async }
      nonisolated var currentDeviceID: String { get }
      func beginAuthorization() async throws -> KimiDeviceAuthorization
      func pollOnce(deviceCode: String) async throws -> KimiPollResult
      func bearerToken(forceRefresh: Bool = false) async throws -> String
      func logout() throws
  }

  enum KimiDeviceIdentity {
      static var current: String { get }   // UserDefaults "feral.kimi.deviceID"，首次生成 UUID
  }

  enum KimiRelay {
      static let origin = "https://code-rc.kimi.com"
      static let authOrigin = "https://auth.kimi.com"
      static let oauthClientID = "17e5f671-d194-4dfb-9706-5516cb48c098"
  }
  ```
- 常量：`authHost=https://auth.kimi.com`、`clientID=17e5f671-d194-4dfb-9706-5516cb48c098`。
- `KimiDeviceIdentity.current`：UserDefaults key `feral.kimi.deviceID`，首次生成 UUID。

- [ ] **Step 1: 写失败的状态机测试**

用 `InMemoryKimiCredentialStore` + `FakeKimiAuthHTTP`：

```swift
#expect(try await auth.pollOnce(deviceCode: "d") == .pending)     // {"error":"authorization_pending"}
#expect(try await auth.pollOnce(deviceCode: "d") == .slowDown)    // {"error":"slow_down"}
#expect(try await auth.pollOnce(deviceCode: "d") == .expired)     // {"error":"expired_token"}
```

刷新轮换测试：第一次 `bearerToken(forceRefresh: true)` 返回 `refresh-2`，并断言 store 里已是 `refresh-2`。

- [ ] **Step 2: 跑测试确认失败**

Run: `... -only-testing:FeralTests/KimiAuthTests`
Expected: 类型不存在。

- [ ] **Step 3: 实现 AuthStore**

`beginAuthorization` POST `/api/oauth/device_authorization`（表单 `client_id` + `X-Msh-*`）；`pollOnce` POST `/api/oauth/token`，把 `authorization_pending/slow_down/access_denied/expired_token` 映射成结果；`bearerToken` 在 access 过期或 `forceRefresh` 时用 `grant_type=refresh_token`，**先写回再返回**；401 由调用方再调一次。

- [ ] **Step 4: 跑测试**（含 Keychain 往返：唯一 service，`defer` 删除）

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/Kimi/KimiAuthStore.swift Feral/Core/Remote/Kimi/KimiError.swift FeralTests/KimiAuthTests.swift
git commit -m "feat(kimi): add OAuth device flow and token refresh"
```

---

### Task 5: 设备列表、工厂与 meta 版本门

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiDeviceClient.swift`
- Create: `Feral/Core/Remote/Kimi/KimiClient.swift`（先只实现 `info`，其余方法 `throw .unsupported`）
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`RemoteAPIFactory`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`、`RemoteComputerStatusStore.swift`
- Modify: `Feral/Features/Remote/RemoteDiagnosticsView.swift`
- Test: `FeralTests/KimiDeviceTests.swift`
- Test: `FeralTests/KimiMetaTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct KimiDevice: Decodable, Equatable, Identifiable, Sendable {
      var deviceID: String
      var alias: String
      var status: String        // online | offline
      var platform: String?
      var clientVersion: String?
      var localBaseURL: String?
      var id: String { deviceID }
      var isOnline: Bool { status == "online" }
  }

  struct KimiDeviceList: Decodable, Equatable, Sendable {
      var devices: [KimiDevice]
      var maxDevices: Int?
  }

  struct KimiDeviceClient {
      init(session: URLSession = .kimi, auth: KimiAuthStore = .shared)
      func devices() async throws -> KimiDeviceList
  }

  extension KimiDevice {
      func server(relayOrigin: String = KimiRelay.origin) -> RemoteServer
  }

  // RemoteModels.swift 的 RemoteServerInfo 增加
  var product: String?
  var kapVersion: String?

  enum RemoteAPIFactory {
      static func make(for server: RemoteServer) -> any RemoteAPI
  }

  final class KimiClient: RemoteAPI, @unchecked Sendable {
      init(server: RemoteServer, auth: KimiAuthStore = .shared, session: URLSession = .kimi)
      var cursorIsNumericOrdinal: Bool { true }
      // 其余 45 个方法先抛 .unsupported，后续任务逐个实现
  }
  ```

- [ ] **Step 1: 写失败测试**

设备映射：`RemoteServer.id == "kimi-dev-1"`、`url == "https://code-rc.kimi.com"`、`deviceID == "dev-1"`、`token.isEmpty`。
meta 请求 URL：`https://code-rc.kimi.com/devices/dev-1/api/v1/meta`。
错误映射：设备离线 404 → `RemoteError("设备离线，或电脑上已关闭远程控制")`；401 → `statusCode == 401`；普通 404 → 保留原文。
版本门：`server_version: 2.6.0` → 错误含「升级」；`product: foo` → 「不是受支持的 Kimi Code」。

- [ ] **Step 2: 跑测试确认失败**

- [ ] **Step 3: 实现**

`devices()` 用 `Bearer auth.bearerToken()` 调 `{relay}/v1/remote/devices`；401 刷新一次重试。`KimiClient` 的请求助手同样在 401 时强制刷新一次；`info` 调 `{base}/api/v1/meta`，拆信封，校验 `product`、KAP 主版本 1、`server_version >= 2.7`。`RemoteAPIFactory` 按 provider 返回；store/status/diagnostics 的默认值改成 `nil` + factory。

- [ ] **Step 4: 跑测试 + 全量 Remote 回归**

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote Feral/Features/Remote/RemoteDiagnosticsView.swift FeralTests
git commit -m "feat(kimi): add relay device list and client factory"
```

---

### Task 6: 会话、项目、模型与搜索

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiWire.swift`（REST DTO）
- Create: `Feral/Core/Remote/Kimi/KimiMapping.swift`（session/project/model）
- Create: `Feral/Core/Remote/Kimi/KimiClient+Sessions.swift`
- Test: `FeralTests/KimiSessionTests.swift`

**Interfaces:**
- Produces:
  ```swift
  enum KimiMapping {
      static func session(_ dto: KimiSessionDTO) -> RemoteSession
      static func project(_ dto: KimiWorkspaceDTO) -> RemoteProject
      static func model(_ dto: KimiModelDTO) -> RemoteModelInfo
  }

  extension RemoteModelInfo {
      /// 会话里的 model ref 可能是 "kimi-code/k3.1-pro"，而 id 可能多带一层 provider。
      func matches(_ ref: String?) -> Bool
  }
  ```
- `KimiClient` 实现：`sessions`、`archivedSessions`、`searchSessions`、`projects`、`createSession`、`renameSession`、`deleteSession`、`setArchived`、`forkSession`、`exportSession`、`models`、`switchModel`、`mcpServers`（只读），以及 `session(id)`、`activeSessionIDs`；`commands`/`agents` 返回 `[]`，`switchAgent`/`setMCPConnected` 抛不支持，`markViewed` 空实现。
- 分页：`page_size=100` + `page_token` 循环；`sort=updated_at_desc`。

- [ ] **Step 1: 写失败的映射/请求测试**

Session JSON 含 `environment_cwd`、`workspace_root`、`activity: "turn"`：断言 `directory` 取 `environment_cwd`、`projectID == workspace_id`、`activeSessionIDs` 含该 id。
`createSession` 请求体：目录命中 workspace 时只有 `workspace_id`；未命中时有 `workspace_root`。
分页：两页 `next_page_token` 合并去重。
`switchModel` 请求体是 `{agent_config:{model:"kimi-code/k3.1-pro"}}`；`commands()`/`agents()` 为空；`mcpServers` 只读映射；`RemoteModelInfo.matches("kimi-code/k3.1-pro")` 为真。

- [ ] **Step 2: 跑测试确认失败**

- [ ] **Step 3: 实现 DTO、映射与 REST 方法**

`models` 映射 `provider → providerID`、`model → modelID`、`display_name → name`、`max_context_size → contextLimit`。`searchSessions` 用 `?query=`。

- [ ] **Step 4: 跑测试**

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/Kimi FeralTests/KimiSessionTests.swift
git commit -m "feat(kimi): map sessions projects and models"
```

---

### Task 7: 轮次映射与历史分页

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiClient+Transcript.swift`
- Modify: `Feral/Core/Remote/Kimi/KimiMapping.swift`
- Test: `FeralTests/KimiTranscriptTests.swift`

**Interfaces:**
- Produces:
  ```swift
  enum KimiMapping {
      static func messages(turn: KimiTurnDTO) -> [RemoteMessage]
      static func messageID(turnID: String, step: Int) -> String   // "\(turnID):\(step)"
      static func tool(from item: KimiToolCallDTO) -> RemoteTool
  }

  // KimiClient
  func media(server: RemoteServer, sessionID: String, fileID: String) async throws -> Data
  ```
- 一个 step 一条 assistant 消息；`reasoning`/`tool_call`/`assistant_message` 合并；`user_message` 独立；`notification`/`system` → `.system`。
- 工具：`display.kind` → input/diff/files；`output` 按任意 JSON 解。
- 历史：`GET .../turns?page_size=N&before_ordinal=`；`nextCursor` = 最旧一轮 ordinal 的字符串；`has_more == false` 为 nil。

- [ ] **Step 1: 写失败的映射测试**

用一段真实形状的 turn：`user_message` → `reasoning` → `tool_call(Bash)` → `assistant_message`。断言消息数、step id `"t1:0"`、工具 input 含 `git status`、diff 来自 `before/after`、`nextCursor` 正确。图片附件只生成 ref；`media` 请求打到 `/sessions/s/media/f`。

- [ ] **Step 2: 跑测试确认失败**

- [ ] **Step 3: 实现映射与分页**

图片附件只生成 `RemoteImage(remote:)`，不拉数据。

- [ ] **Step 4: 跑测试**

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/Kimi FeralTests/KimiTranscriptTests.swift
git commit -m "feat(kimi): map turns into remote transcript"
```

---

### Task 8: WebSocket 传输、订阅与心跳

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiTransport.swift`
- Create: `Feral/Core/Remote/Kimi/KimiLive.swift`
- Create: `Feral/Core/Remote/Kimi/KimiFrameRouter.swift`
- Modify: `Feral/Core/Remote/Kimi/KimiClient.swift`（`events`/`focusSession` 委托 live）
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`focusSession`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（focus / connected）
- Test: `FeralTests/KimiTransportTests.swift`
- Test: `FeralTests/KimiRouterTests.swift`

**Interfaces:**
- Produces:
  ```swift
  protocol KimiTransport: Sendable {
      func open(url: URL, headers: [String: String]) async throws
      func frames() -> AsyncThrowingStream<String, Error>
      func send(_ text: String) async throws
      func close() async
  }

  actor KimiLive {
      init(server: RemoteServer, auth: KimiAuthStore = .shared,
           transport: any KimiTransport = URLSessionWebSocketTransport(),
           clientID: String = KimiDeviceIdentity.current)
      nonisolated func events() -> AsyncThrowingStream<RemoteEvent, Error>
      func focus(sessionID: String?) async
  }

  struct KimiFrameRouter {
      mutating func focus(_ sessionID: String?)
      mutating func handle(_ text: String) -> [RemoteEvent]   // ping 由 Live 处理，不经过这里
  }
  ```
- WS URL：`wss://code-rc.kimi.com/devices/<id>/api/v1/ws?client_id=<clientID>`；header 只有 Authorization。
- 连接后发 `subscribe{request_id,session_id}`；`ping` → `pong`（带 nonce 原样回传）。

- [ ] **Step 1: 写失败的 transport 测试**

`FakeKimiTransport` 记录 `open/sent/close`。测试：`open` 收到的 header 含 `Authorization`；`focus("s")` 后发出的第一帧是 `subscribe`；收到 `{"type":"ping","nonce":"n"}` 后发出 `{"type":"pong","nonce":"n"}`；transport 抛错时 `events()` 以错误结束；关闭后重新 `events()` 会重新 `open` 并重新 `subscribe`。

- [ ] **Step 2: 写失败的 router 测试**

推 `turns` 快照 → `.snapshot`；推 `item.delta{field:"text",item_id}` → `.textDelta`，messageID 是 `turn:step`；推 `session_event{change:"renamed"}` → `.sessionRenamed`；推 `task.list` → `.tasks`；推 `agent` → `.agentState`；推 `interaction` → `.permissionAsked/.formCreated`。`turns.removed` 在 v1 忽略，靠下一次快照/REST 收敛。

- [ ] **Step 3: 跑测试确认失败**

- [ ] **Step 4: 实现 transport/live/router 与 store focus**

`URLSessionWebSocketTransport` 用 `URLSessionWebSocketTask`；接收循环把文本帧送进 `AsyncThrowingStream`。`KimiLive` 维护请求/响应表、订阅状态、ping/pong；重连时重新 `subscribe`。store 在 `.connected` 与切换会话时调用 `focusSession`。

- [ ] **Step 5: 跑测试 + 全量 Remote**

- [ ] **Step 6: Commit**

```bash
git add Feral/Core/Remote/Kimi Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteMonitorStore.swift FeralTests
git commit -m "feat(kimi): stream sessions over the relay websocket"
```

---

### Task 9: 发送、插话、停止与排队

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiClient+Prompts.swift`
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`prompt` 返回回执）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（发送后 inbox）
- Modify: `FeralTests/FakeRemoteAPI.swift`（`prompt` 回执）
- Test: `FeralTests/KimiPromptTests.swift`

**Interfaces:**
- Produces:
  ```swift
  enum RemotePromptStatus: String, Equatable, Sendable { case running, queued, blocked, failed }

  struct RemotePromptReceipt: Equatable, Sendable {
      var promptID: String
      var userMessageID: String?
      var status: RemotePromptStatus
  }

  // RemoteAPI
  func prompt(...) async throws -> RemotePromptReceipt
  ```
- Kimi：`POST /prompts`（queue）或 `/steer`（interrupt），`prompt_id = messageID`；图片用 base64；`cancelInbox` → `prompts/{id}:abort`。

- [ ] **Step 1: 写失败的请求体测试**

断言 `msg_1` body 的 `content` 含 `{type:"text"}` 与 `{type:"image",source:{kind:"base64"}}`；steer 打到 `/steer`；`cancelInbox` 打到 `:abort`。
回执 `status:"queued"` 时 store 的 `inbox` 出现 `promptID`；`running` 时没有。

- [ ] **Step 2: 跑测试确认失败**

- [ ] **Step 3: 实现**

OpenCode 的 `prompt` 返回 `.running`；store 在收到 `.queued` 时合成 inbox 项，收到 user_message `prompt_ids` 时移除。

- [ ] **Step 4: 跑测试 + 现有 OpenCode 发送用例**

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote FeralTests/KimiPromptTests.swift
git commit -m "feat(kimi): send prompts and reconcile the queue"
```

---

### Task 10: 审批与提问

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiClient+Interactions.swift`
- Modify: `Feral/Core/Remote/RemoteModels.swift`（`RemoteFormValue.selection`）
- Modify: `Feral/Features/Remote/RemoteRequestCards.swift`（选项 + 其他）
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`pendingRequests` 加 sessionID）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（refreshPending）
- Modify: `FeralTests/FakeRemoteAPI.swift`（`pendingRequests`）
- Test: `FeralTests/KimiInteractionTests.swift`
- Test: `FeralTests/RemoteFormValueTests.swift`

**Interfaces:**
- Produces:
  ```swift
  // RemoteFormValue 新增
  case selection(optionIDs: [String], other: String?)

  // RemoteAPI 改为
  func pendingRequests(server: RemoteServer, sessionID: String,
                       directory: String) async throws -> RemotePendingRequests

  enum KimiAnswers {
      static func json(_ answers: [String: RemoteFormValue]) -> [String: Any]
  }
  ```
- `RemoteFormValue.selection` 只在运行时产生；解码不产出；编码降级为 `.string` / `.strings`（OpenCode 兼容）。
- `once → approved`、`always → approved + scope:"session"`、`reject → rejected`。
- 提问：`single/multi/other/multi_with_other/skipped/dismissed` 精确形状。

- [ ] **Step 1: 写失败的应答映射测试**

```swift
@Test("单选 + 其他 编码为回答")
func singleOther() {
    #expect(KimiAnswers.json(["q_0": .selection(["opt_0_1"], nil)])
        as NSDictionary == ["q_0": ["kind": "single", "option_id": "opt_0_1"]] as NSDictionary)
    #expect(KimiAnswers.json(["q_0": .selection(["opt_0_1"], "自己写")])
        as NSDictionary == ["q_0": ["kind": "multi_with_other",
                                     "option_ids": ["opt_0_1"], "other_text": "自己写"]] as NSDictionary)
}

@Test("selection 不参与解码，编码降级")
func selectionCodableFallback() throws {
    let data = try JSONEncoder().encode(RemoteFormValue.selection(["a"], "b"))
    let decoded = try JSONDecoder().decode(RemoteFormValue.self, from: data)
    #expect(decoded == .strings(["a", "b"]))
}
```

- [ ] **Step 2: 跑测试确认失败**

- [ ] **Step 3: 实现**

`GET /interactions` 映射成 `RemotePendingRequests`；`POST /interactions/{id}` 写审批/提问应答；`cancelForm` → `dismissed: true`。store 的 `refreshPending` 传 sessionID。

- [ ] **Step 4: 跑测试 + 现有审批用例**

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote FeralTests/KimiInteractionTests.swift
git commit -m "feat(kimi): answer approvals and questions"
```

---

### Task 11: 文件与后台任务

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiClient+Files.swift`
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`listDirectory` 加 directory）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`、`Feral/Features/Remote/RemoteFilesView.swift`（如签名变化）
- Modify: `FeralTests/FakeRemoteAPI.swift`（`listDirectory`）
- Test: `FeralTests/KimiFilesTasksTests.swift`

**Interfaces:**
- Produces:
  ```swift
  func listDirectory(server: RemoteServer, directory: String, path: String?) async throws -> RemoteFileListing

  // KimiLive
  func stopTask(_ taskID: String) async throws
  func shells() async -> [RemoteShell]
  func jobs() async -> [RemoteJob]
  func output(taskID: String) async -> String
  ```
- list：先 `workspace = directory`，失败再找最长前缀 root；read：`fs:content` + 前缀校验；任务：`task.list`/`task.output`/`task.stop`。

- [ ] **Step 1: 写失败测试**

`listDirectory` 请求 body 的 `workspace/path` 正确；越界 `readFile` 在发请求前抛错；`runningShells` 从缓存过滤 `kind=shell/status=running`；`stopShell` 发出 `task.stop`。

- [ ] **Step 2: 跑测试确认失败**

- [ ] **Step 3: 实现并修 OpenCode/Fake 签名**

- [ ] **Step 4: 跑测试 + `FeralTests/RemoteFilesShellCacheTests`**

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote Feral/Features/Remote/RemoteFilesView.swift FeralTests
git commit -m "feat(kimi): browse workspace files and control tasks"
```

---

### Task 12: 登录、设备选择与入口分流

**Files:**
- Create: `Feral/Features/Remote/KimiLoginView.swift`
- Create: `Feral/Features/Remote/KimiDevicePickerView.swift`
- Create: `Feral/Core/Remote/Kimi/KimiDeviceStore.swift`
- Modify: `Feral/Features/Remote/RemotePairingView.swift`
- Modify: `Feral/App/HomeView.swift:86-95,225-235`
- Modify: `Feral/Features/Chat/SettingSheet.swift`
- Modify: `Feral/Features/Remote/RemoteConnectionBanner.swift`
- Test: `FeralTests/KimiDeviceStoreTests.swift`

**Interfaces:**
- Produces:
  ```swift
  protocol KimiDeviceLoading: Sendable {
      func devices() async throws -> KimiDeviceList
  }
  extension KimiDeviceClient: KimiDeviceLoading {}

  @MainActor @Observable final class KimiDeviceStore {
      enum Phase: Equatable { case idle, loading, loaded, failed(String) }
      init(client: any KimiDeviceLoading)
      private(set) var devices: [KimiDevice]
      private(set) var phase: Phase
      func load() async
  }

  @MainActor @Observable final class KimiLoginCoordinator {
      enum Phase: Equatable { case idle, authorizing, waiting, failed(String) }
      init(auth: KimiAuthStore = .shared)
      private(set) var phase: Phase
      func start() async       // beginAuthorization + ASWebAuthenticationSession + poll
      func cancel()
  }
  ```
- 添加电脑：先选 `RemoteProvider`；Kimi → 未登录显示登录，已登录显示设备列表；OpenCode 原流程不变。
- `unauthorized` 的「重新配对」按 provider 分流；Kimi 打开设备列表/登录。

- [ ] **Step 1: 写失败的 DeviceStore 测试**

用 `FakeKimiDeviceClient`：loading → loaded；失败进 `.failed` 且保留旧列表；离线设备 `isOnline == false`。

- [ ] **Step 2: 跑测试确认失败**

- [ ] **Step 3: 实现 UI 与入口**

`KimiLoginView` 用 `ASWebAuthenticationSession` + 轮询；登录成功刷新设备。Provider picker 放在 `RemotePairingView` 顶部；`HomeView` 的 repair sheet 传当前 provider。

- [ ] **Step 4: 跑测试 + 手动检查入口文案**

- [ ] **Step 5: Commit**

```bash
git add Feral/Features/Remote Feral/Features/Chat/SettingSheet.swift Feral/App/HomeView.swift Feral/Core/Remote/Kimi FeralTests
git commit -m "feat(kimi): add login and device picker"
```

---

### Task 13: Capability 隐藏、诊断与图片 UI

**Files:**
- Modify: `Feral/App/HomeView.swift:311-325`
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift:20-26,425-475`
- Modify: `Feral/Features/Remote/RemoteControlView.swift:45-116`
- Modify: `Feral/Features/Remote/RemoteTranscriptView.swift:278-345`
- Modify: `Feral/Features/Remote/RemoteDiagnosticsView.swift`
- Test: `FeralTests/RemoteCapabilityTests.swift`

**Interfaces:**
- 使用 `store.capabilities` 与 `store.loadRemoteImage`。

- [ ] **Step 1: 写失败的 capability 测试**

断言 `.kimiCode` 的 `readReceipts/agentSwitching/mcpToggle/globalTextSearch` 全为 false，`.openCode` 全为 true；`forProvider` 一一对应。

- [ ] **Step 2: 跑 Task 1 的 capability 测试作为回归**

Run: `... -only-testing:FeralTests/RemoteProviderMigrationTests`
Expected: PASS；随后手动检查 Kimi 电脑不出现 Catch Up、Agent、MCP 开关、未读点。

- [ ] **Step 3: 实现隐藏与诊断**

Catch Up 不渲染；未读点/颜色不渲染；Agent 区块不渲染；MCP 只读；模型勾选用 `model.matches(session.model)`；诊断显示 provider/版本/KAP/relay；缩略图点击加载 ref；展开工具卡显示 input。

- [ ] **Step 4: 跑测试 + 手动检查 Kimi/OpenCode 两种电脑**

- [ ] **Step 5: Commit**

```bash
git add Feral/App/HomeView.swift Feral/Features/Remote FeralTests/RemoteCapabilityTests.swift
git commit -m "feat(kimi): hide unsupported controls and load images lazily"
```

---

### Task 14: 集成、文档与验收

**Files:**
- Test: `FeralTests/KimiIntegrationTests.swift`
- Modify: `README.md`（Computer 段加 Kimi 登录/设备说明）
- Modify: `docs/superpowers/specs/2026-12-09-kimi-code-relay-design.md`（状态改「已实现」）

**Interfaces:**
- 用 `MockRemoteServer` 提供 auth/devices/meta/sessions/turns，串起「登录态 → 设备 → `RemoteServer` → `info` → `sessions`」。

- [ ] **Step 1: 写失败的集成测试**

预置 in-memory credential 与 `MockRemoteServer.session()`，直接构造 `KimiClient(server:auth:session:)`；mock 返回 `devices` 与 `meta`，断言 `info.version == "2.9.1"`、`sessions()` 返回一条。另断言 `RemoteAPIFactory.make(for: kimiServer) is KimiClient`。

- [ ] **Step 2: 跑测试确认失败**

- [ ] **Step 3: 补齐 mock 与 README**

README 写清：Kimi 付费会员、电脑开 `kimi rc` 或桌面版远程控制、手机登录同一账号、设备离线时怎么办、relay 的 10 MiB 限制。

- [ ] **Step 4: 全量验证**

Run: `make test`
Expected: `Test run with ... passed` / 全部用例通过；再按手动清单在真机跑一轮：登录 → 选设备 → 发消息 → 审批 → 提问 → 停止 → 文件 → Shell → 图片。

- [ ] **Step 5: Commit**

```bash
git add README.md docs/superpowers/specs/2026-12-09-kimi-code-relay-design.md FeralTests/KimiIntegrationTests.swift
git commit -m "test(kimi): cover relay flow end to end"
```
