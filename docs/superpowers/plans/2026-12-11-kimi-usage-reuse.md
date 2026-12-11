# Kimi Code 用量复用 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在设置页显示 Kimi Code 订阅额度，并复用 OpenCode Go 已有的订阅用量 UI 与加载状态。

**Architecture:** 先把 `OpenCodeUsageSection` 里的通用订阅展示抽成
`SubscriptionUsageSection` + `SubscriptionUsageSource`；OpenCode 和 Kimi 各写一个
adapter 把各自响应映射成 `SubscriptionUsageSnapshot`。Kimi 侧新增
`KimiAuthStore.accessToken()` 和 `KimiUsageClient`，设置页在 Kimi 登录区下方插入
`KimiUsageSection`。

**Tech Stack:** iOS 26 / SwiftUI / Swift Testing / URLSession / Keychain

**Spec:** `docs/superpowers/specs/2026-12-11-kimi-usage-reuse-design.md`

## Global Constraints

- iOS 26，SwiftUI + Swift Testing，`SWIFT_STRICT_CONCURRENCY: minimal`。
- 沿用现有中文文案风格；设置页文案保持简短。
- 用量只在内存里，不落库；不改聊天 / 远程电脑请求链路。
- 端点未公开，所有窗口按可选解码；单个窗口坏掉不能拖垮整块。
- 只支持国内站 `https://api.kimi.com/coding/v1/usages`，不做国际站。
- 不展示按模型 token / 成本、加油包余额、会员等级。
- OpenCode 订阅用量抽取后外观和行为必须保持不变。

## Review Focus

- Kimi 旧版响应里数字是字符串、`used` 可能缺失：每周比例仍能从 `limit - remaining` 算对。
- 用量请求 401：只强制刷新一次 token，然后用新 token 重试；不能无限循环或双刷。
- 设置页打开时 Kimi 登录/退出：用量区应显示/收起登录提示并重新加载，不能留着旧行。
- 单个窗口缺 `used_ratio` 或 `reset_time` 格式坏掉：其他窗口仍显示。
- OpenCode 抽取后：三档百分比、`status` 橙色提示、重置时间、失败保留旧数据都不变。

---

### Task 1: 抽出通用订阅用量并重构 OpenCode

**Files:**
- Create: `Feral/Features/Chat/Usage/UsageLoadState.swift`
- Create: `Feral/Features/Chat/Usage/SubscriptionUsage.swift`
- Create: `Feral/Features/Chat/Usage/UsageSectionControls.swift`
- Create: `Feral/Features/Chat/Usage/SubscriptionUsageSection.swift`
- Create: `Feral/Features/Chat/Usage/OpenCodeSubscriptionSource.swift`
- Modify: `Feral/Features/Chat/OpenCodeUsageSection.swift`
- Test: `FeralTests/OpenCodeUsageTests.swift`

**Interfaces:**
- Consumes: 现有 `OpenCodeUsage`, `OpenCodeUsageClient`, `OpenCodeUsageError`。
- Produces:
  - `UsageLoadState<Value: Equatable>`：与现有 `OpenCodeLoadState` 完全同 API。
  - `SubscriptionUsageWindow(id:title:usedFraction:resetsAt:status:)`
  - `SubscriptionUsageSnapshot(windows:)`
  - `SubscriptionUsageAvailability.available(_:)` / `.unavailable`
  - `protocol SubscriptionUsageSource: Sendable { var unavailableMessage: String; func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability }`
  - `SubscriptionUsageSection(title:footer:reloadToken:source:)`
  - `OpenCodeSubscriptionSource(client:)`

- [ ] **Step 1: 在 `FeralTests/OpenCodeUsageTests.swift` 加两个失败测试**

```swift
@Test("OpenCode 订阅额度映射成通用窗口")
func subscriptionSourceMapsWindows() async throws {
    MockUsageURLProtocol.respond(status: 200, body: fullUsageBody)
    let source = OpenCodeSubscriptionSource(
        client: OpenCodeUsageClient(
            session: mockUsageSession(),
            credential: { "sk-test" }
        )
    )

    let availability = try await source.loadSubscriptionUsage()

    guard case .available(let snapshot) = availability else {
        Issue.record("应当有额度")
        return
    }
    #expect(snapshot.windows.map(\.title) == ["5 小时", "本周", "本月"])
    #expect(snapshot.windows[0].usedFraction == 0.05)
    #expect(snapshot.windows[0].status == "ok")
    #expect(snapshot.windows[0].resetsAt != nil)
}

@Test("OpenCode 未登录映射为 unavailable")
func subscriptionSourceUnavailable() async throws {
    let source = OpenCodeSubscriptionSource(
        client: OpenCodeUsageClient(
            session: mockUsageSession(),
            credential: { nil }
        )
    )

    #expect(try await source.loadSubscriptionUsage() == .unavailable)
}
```

- [ ] **Step 2: 跑测试确认编译失败**

Run:

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/OpenCodeUsageTests
```

Expected: 编译失败，提示 `OpenCodeSubscriptionSource` 不存在。

- [ ] **Step 3: 写 `UsageLoadState.swift`**

把现有 `OpenCodeLoadState` 整个结构原样搬过去，改名为 `UsageLoadState`。API 不变：
`reset()`、`beginRefresh(replacing:)`、`isCurrent(_:)`、`endRefresh(_:)`、`succeed(_:)`、
`fail(_:)`、`markUnavailable()`。

在 `OpenCodeUsageSection.swift` 顶部保留兼容别名：

```swift
typealias OpenCodeUsageLoadState = UsageLoadState<OpenCodeUsage>
typealias OpenCodeModelUsageLoadState = UsageLoadState<[OpenCodeModelUsage]>
```

- [ ] **Step 4: 写 `SubscriptionUsage.swift`**

```swift
import Foundation

struct SubscriptionUsageWindow: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let usedFraction: Double
    let resetsAt: Date?
    let status: String?

    init(
        id: String,
        title: String,
        usedFraction: Double,
        resetsAt: Date? = nil,
        status: String? = nil
    ) {
        self.id = id
        self.title = title
        self.usedFraction = min(max(usedFraction, 0), 1)
        self.resetsAt = resetsAt
        self.status = status
    }

    var percent: Int { Int((usedFraction * 100).rounded()) }
}

struct SubscriptionUsageSnapshot: Equatable, Sendable {
    let windows: [SubscriptionUsageWindow]
}

enum SubscriptionUsageAvailability: Equatable, Sendable {
    case available(SubscriptionUsageSnapshot)
    case unavailable
}

protocol SubscriptionUsageSource: Sendable {
    var unavailableMessage: String { get }
    func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability
}
```

- [ ] **Step 5: 写 `UsageSectionControls.swift`**

把 OpenCode 用量区现有的四个小控件抽成共享 View，供通用订阅区和模型用量区共用：

```swift
struct UsageLoadingRow: View {
    let title: String
    // HStack: ProgressView + secondary text
}

struct UsageErrorRow: View {
    let message: String
    let isRefreshing: Bool
    let retry: () async -> Void
    // 红色 footnote + UsageRetryButton
}

struct UsageRefreshButton: View {
    let isRefreshing: Bool
    let action: () async -> Void
    // 文案：刷新中… / 刷新；.font(.caption).buttonStyle(.borderless)
}

struct UsageRetryButton: View {
    let isRefreshing: Bool
    let action: () async -> Void
    // 文案：重试中… / 重试
}
```

- [ ] **Step 6: 写 `SubscriptionUsageSection.swift`**

```swift
struct SubscriptionUsageSection: View {
    let title: String
    let footer: String
    var reloadToken: Int = 0
    let source: any SubscriptionUsageSource

    @State private var state = UsageLoadState<SubscriptionUsageSnapshot>()
    // Section { content } header { title + refresh } footer { Text(footer) }
    // .task(id: reloadToken) { state.reset(); await load() }
}
```

内容四态与现有 OpenCode 订阅区一致：

- `.loading` → `UsageLoadingRow(title: "正在读取用量…")`
- `.unavailable` → `source.unavailableMessage` + `UsageRetryButton`
- `.failed(message)` → `UsageErrorRow`
- `.loaded(snapshot)` → 每行 `title`、百分比、`ProgressView`、`resetsAt` 的
  `DateFormat.shortDateTimeText`；`status != "ok"` 时橙色显示；空窗口显示
  「服务端没有返回可显示的额度。」；`refreshError` 保留旧行并追加错误行。

颜色阈值：`<70%` 绿、`70%...89%` 橙、`>=90%` 红。

- [ ] **Step 7: 写 `OpenCodeSubscriptionSource.swift`**

```swift
struct OpenCodeSubscriptionSource: SubscriptionUsageSource {
    var client: OpenCodeUsageClient = .init()

    var unavailableMessage: String {
        OpenCodeUsageError.notSignedIn.localizedDescription
    }

    func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability {
        // client.fetch()
        // rolling -> "5 小时", weekly -> "本周", monthly -> "本月"
        // .notSignedIn -> .unavailable
    }
}
```

把 `OpenCodeUsage.Window.fraction`、`resetsAt`、`status` 映射到
`SubscriptionUsageWindow`。

- [ ] **Step 8: 重构 `OpenCodeUsageSection.swift`**

- 删除已迁走的 `OpenCodeLoadState` 和订阅区状态/行/加载方法。
- `body` 变成：

```swift
Group {
    SubscriptionUsageSection(
        title: "订阅用量",
        footer: "OpenCode Go 订阅额度，数据来自服务端。",
        reloadToken: reloadToken,
        source: OpenCodeSubscriptionSource()
    )
    modelsSection
}
.task(id: reloadToken) {
    models.reset()
    await loadModels()
}
```

- 模型用量区的 `loadingRow` / `errorRow` / `refreshButton` / `retryButton` 改用
  `UsageLoadingRow` / `UsageErrorRow` / `UsageRefreshButton` / `UsageRetryButton`。
- `sectionLabel` 的泛型状态从 `OpenCodeLoadState` 改成 `UsageLoadState`。

- [ ] **Step 9: 跑测试确认通过**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/OpenCodeUsageTests
```

Expected: PASS，原有 OpenCode 用量测试全部仍通过。

- [ ] **Step 10: 编译并提交**

Run:

```bash
make build
git add Feral/Features/Chat/Usage Feral/Features/Chat/OpenCodeUsageSection.swift \
  FeralTests/OpenCodeUsageTests.swift
git commit -m "refactor(usage): extract shared subscription usage section"
```

---

### Task 2: KimiAuthStore 暴露 access token

**Files:**
- Modify: `Feral/Core/Remote/Kimi/KimiAuthStore.swift`
- Test: `FeralTests/KimiAuthTests.swift`

**Interfaces:**
- Consumes: 现有 `KimiAuthStore.bearerToken(forceRefresh:)`、`refresh(_:)`。
- Produces:
  - `func accessToken(forceRefresh: Bool = false) async throws -> String`
  - `bearerToken(forceRefresh:)` 行为不变，仍返回 refresh token。

- [ ] **Step 1: 在 `KimiAuthTests.swift` 加三个失败测试**

```swift
@Test("有效 access token 不触发刷新")
func accessTokenSkipsRefresh() async throws {
    let http = FakeKimiAuthHTTP()
    let store = InMemoryKimiCredentialStore(credential())
    let auth = makeAuth(http: http, store: store)

    #expect(try await auth.accessToken() == "a1")
    #expect(http.calls.isEmpty)
}

@Test("强制刷新返回新 access token 并写回")
func accessTokenRefreshRotates() async throws {
    let http = FakeKimiAuthHTTP()
    http.responses["/api/oauth/token"] = Data(#"""
    {"access_token":"a2","refresh_token":"r2","expires_in":3600,"token_type":"Bearer"}
    """#.utf8)
    let store = InMemoryKimiCredentialStore(credential(refresh: "r1", expiresAt: now))
    let auth = makeAuth(http: http, store: store)

    #expect(try await auth.accessToken(forceRefresh: true) == "a2")
    #expect(store.credential?.accessToken == "a2")
    #expect(store.credential?.refreshToken == "r2")
}

@Test("bearerToken 和 accessToken 共享一次刷新")
func accessAndRelayShareRefresh() async throws {
    let http = FakeKimiAuthHTTP()
    http.responses["/api/oauth/token"] = Data(#"""
    {"access_token":"a2","refresh_token":"r2","expires_in":3600}
    """#.utf8)
    let store = InMemoryKimiCredentialStore(credential(refresh: "r1", expiresAt: now))
    let auth = makeAuth(http: http, store: store)

    async let relay = auth.bearerToken(forceRefresh: true)
    async let usage = auth.accessToken(forceRefresh: true)
    let values = try await (relay, usage)

    #expect(values.0 == "r2")
    #expect(values.1 == "a2")
    #expect(http.calls.count == 1)
}
```

- [ ] **Step 2: 跑测试确认失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/KimiAuthTests
```

Expected: 编译失败，提示 `accessToken` 不存在。

- [ ] **Step 3: 重构 `KimiAuthStore`**

把：

```swift
private var refreshTask: Task<String, any Error>?
private func refresh(_ current: KimiCredential) async throws -> String
```

改成：

```swift
private var refreshTask: Task<KimiCredential, any Error>?

func bearerToken(forceRefresh: Bool = false) async throws -> String {
    try await credential(forceRefresh: forceRefresh).refreshToken
}

func accessToken(forceRefresh: Bool = false) async throws -> String {
    try await credential(forceRefresh: forceRefresh).accessToken
}

private func credential(forceRefresh: Bool) async throws -> KimiCredential {
    guard let current = try credentials.load() else {
        throw KimiAuthError.notLoggedIn
    }
    if !forceRefresh, current.expiresAt > now() {
        return current
    }
    if let refreshTask {
        return try await refreshTask.value
    }
    let task = Task { try await self.refresh(current) }
    refreshTask = task
    defer { refreshTask = nil }
    return try await task.value
}

private func refresh(_ current: KimiCredential) async throws -> KimiCredential {
    // 原逻辑不变，最后返回 updated
}
```

- [ ] **Step 4: 跑测试确认通过**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/KimiAuthTests
```

Expected: PASS，包括原有 refresh 轮换和并发只刷一次测试。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/Kimi/KimiAuthStore.swift FeralTests/KimiAuthTests.swift
git commit -m "feat(kimi): expose access token for usage requests"
```

---

### Task 3: Kimi 用量客户端与解码

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiUsage.swift`
- Test: `FeralTests/KimiUsageTests.swift`

**Interfaces:**
- Consumes: `KimiAuthStore.accessToken(forceRefresh:)`、`KimiDate.optional(_:)`。
- Produces:
  - `struct KimiCodeUsage: Equatable, Sendable`，字段
    `fiveHour` / `weekly` / `monthTotal`，每个是可选 `Window`。
  - `KimiCodeUsage.Window`：`usedFraction: Double`、`resetsAt: Date?`、
    `clampedFraction: Double`。
  - `enum KimiUsageError: LocalizedError, Equatable`：
    `notLoggedIn`、`unauthorized`、`unsupported`、`frozen`、`http(Int)`、
    `invalidResponse`、`transport(String)`。
  - `struct KimiUsageClient: Sendable`
    - `static let endpoint`
    - `init(session: URLSession = .shared, credential: CredentialProvider? = nil)`
    - `func fetch() async throws -> KimiCodeUsage`
    - `func fetch(token: String) async throws -> KimiCodeUsage`
    - `CredentialProvider = @Sendable (_ forceRefresh: Bool) async throws -> String`

- [ ] **Step 1: 写 `FeralTests/KimiUsageTests.swift` 的失败测试**

测试 helper：新增一个 `MockKimiUsageURLProtocol`，支持按顺序返回多个响应，供
401→200 重试用例使用；同时记录每次请求。

至少覆盖这些断言：

```swift
@Test("新版 usages 解码")
func decodesNewShape() async throws {
    let client = KimiUsageClient(session: mockSession(), credential: { _ in "token" })
    let usage = try await client.fetch(token: "token")

    #expect(usage.fiveHour?.usedFraction == 0.42)
    #expect(usage.weekly?.usedFraction == 0.86)
    #expect(usage.monthTotal?.usedFraction == 0.31)
    #expect(usage.fiveHour?.resetsAt != nil)
}

@Test("旧版 usage 和 limits 解码")
func decodesLegacyShape() async throws {
    // usage: limit 100, remaining 75 -> weekly 0.25
    // limits[0]: duration 300, used 40, limit 100 -> fiveHour 0.4
}

@Test("新版优先，旧版补缺")
func prefersNewAndFillsLegacy() async throws {
    // usages.limit_5h = 0.1, usage = 25/100
    // fiveHour == 0.1, weekly == 0.25
}

@Test("坏窗口只丢自己")
func badWindowDoesNotDropOthers() async throws {
    // limit_5h 缺 used_ratio, limit_7d = 0.5
    // fiveHour == nil, weekly != nil
}

@Test("请求头和 URL 正确")
func requestShape() async throws {
    // GET https://api.kimi.com/coding/v1/usages
    // Authorization: Bearer token
    // Accept: application/json
    // User-Agent: Feral/0.1.0
}

@Test("401 后强制刷新一次并重试")
func retriesOnceAfter401() async throws {
    // 第一次 401，第二次 200；credential 记录 [false, true]
    // 两次请求的 Authorization 分别是 Bearer stale / Bearer fresh
}

@Test("错误映射")
func mapsErrors() async throws {
    // 401/403 -> unauthorized
    // 403 + access_terminated_error -> frozen
    // 404 -> unsupported
    // 500 -> http(500)
    // 坏 JSON -> invalidResponse
    // URLSession 抛错 -> transport
}
```

测试 fixture 使用：

```json
{
  "usages": {
    "limit_5h": {"used_ratio": 0.42, "reset_time": "2026-12-11T15:00:00.000Z"},
    "limit_7d": {"used_ratio": "0.86", "reset_time": "2026-12-15T00:00:00Z"},
    "limit_month_total": {"used_ratio": 0.31, "reset_time": "2027-01-01T00:00:00Z"}
  }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/KimiUsageTests
```

Expected: 编译失败，提示 `KimiUsageClient` / `KimiCodeUsage` 不存在。

- [ ] **Step 3: 写 `KimiUsage.swift`**

解码规则：

- 新版 `usages.limit_5h` / `limit_7d` / `limit_month_total`：
  - `used_ratio` 兼容数字 / 字符串，必须存在，否则这一档丢掉。
  - `reset_time` 用 `KimiDate.optional`，坏掉只隐藏重置时间。
- 旧版 `usage` → 每周；`limits[]` 中 `window.duration == 300` 且
  `timeUnit` 含 `MINUTE` → 5 小时。
- 旧版数字兼容 Int / Double / String。
- 旧版 `used` 缺失时用 `limit - remaining`；`limit <= 0` 或信息不足则丢窗口。
- 同一窗口新版优先，缺失时用旧版补。
- `limit_month_code` 不读取、不展示。
- `fetch(token:)` 请求并解码；`fetch()` 先取 token，401 时
  `accessToken(forceRefresh: true)` 一次后重试。
- 403 响应体含 `access_terminated_error` 映射 `.frozen`；其他 403 映射
  `.unauthorized`；404 映射 `.unsupported`。

- [ ] **Step 4: 跑测试确认通过**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/KimiUsageTests
```

Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/Kimi/KimiUsage.swift FeralTests/KimiUsageTests.swift
git commit -m "feat(kimi): add usage client and decoder"
```

---

### Task 4: Kimi 设置区与登录联动

**Files:**
- Create: `Feral/Features/Chat/KimiUsageSection.swift`
- Modify: `Feral/Features/Chat/SettingSheet.swift`
- Test: `FeralTests/KimiUsageTests.swift`

**Interfaces:**
- Consumes: `SubscriptionUsageSection`、`SubscriptionUsageSource`、`KimiUsageClient`、
  `KimiAuthStore.isLoggedIn`。
- Produces:
  - `struct KimiSubscriptionSource: SubscriptionUsageSource`，`client` 可注入。
  - `struct KimiUsageSection: View { var reloadToken: Int = 0 }`

- [ ] **Step 1: 在 `KimiUsageTests.swift` 加失败的 source 映射测试**

```swift
@Test("Kimi 订阅额度映射成通用窗口")
func kimiSourceMapsWindows() async throws {
    MockKimiUsageURLProtocol.respond(sequence: [
        (200, newShapeBody)
    ])
    let source = KimiSubscriptionSource(
        client: KimiUsageClient(
            session: mockSession(),
            credential: { _ in "token" }
        )
    )

    let availability = try await source.loadSubscriptionUsage()

    guard case .available(let snapshot) = availability else {
        Issue.record("应当有额度")
        return
    }
    #expect(snapshot.windows.map(\.title) == ["5 小时", "本周", "本月"])
    #expect(snapshot.windows[0].usedFraction == 0.42)
}

@Test("Kimi 未登录映射为 unavailable")
func kimiSourceUnavailable() async throws {
    let source = KimiSubscriptionSource(
        client: KimiUsageClient(
            session: mockSession(),
            credential: { _ in throw KimiAuthError.notLoggedIn }
        )
    )

    #expect(try await source.loadSubscriptionUsage() == .unavailable)
}
```

- [ ] **Step 2: 跑测试确认失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/KimiUsageTests
```

Expected: 编译失败，提示 `KimiSubscriptionSource` 不存在。

- [ ] **Step 3: 写 `KimiUsageSection.swift`**

```swift
struct KimiSubscriptionSource: SubscriptionUsageSource {
    var client: KimiUsageClient = .init()

    var unavailableMessage: String { "登录 Kimi 后可查看用量。" }

    func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability {
        // client.fetch()
        // fiveHour -> "5 小时", weekly -> "本周", monthTotal -> "本月"
        // 三个窗口都空 -> throw KimiUsageError.unsupported
        // .notLoggedIn -> .unavailable
    }
}

struct KimiUsageSection: View {
    var reloadToken: Int = 0

    @State private var isLoggedIn = false

    var body: some View {
        Group {
            if isLoggedIn {
                SubscriptionUsageSection(
                    title: "Kimi Code 用量",
                    footer: "Kimi Code 订阅额度，数据来自服务端。",
                    reloadToken: reloadToken,
                    source: KimiSubscriptionSource()
                )
            }
        }
        .task(id: reloadToken) {
            isLoggedIn = await KimiAuthStore.shared.isLoggedIn
        }
    }
}
```

- [ ] **Step 4: 修改 `SettingSheet.swift`**

加：

```swift
@State private var kimiAuthEpoch = 0
```

把 Kimi 登录区改成：

```swift
Section("Kimi Code") {
    KimiLoginView(onChanged: {
        onRefreshComputers()
        kimiAuthEpoch += 1
    })
}
KimiUsageSection(reloadToken: kimiAuthEpoch)
```

- [ ] **Step 5: 跑测试确认通过**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/KimiUsageTests
```

Expected: PASS。

- [ ] **Step 6: 编译并提交**

```bash
make build
git add Feral/Features/Chat/KimiUsageSection.swift Feral/Features/Chat/SettingSheet.swift \
  FeralTests/KimiUsageTests.swift
git commit -m "feat(kimi): show subscription usage in settings"
```

---

### Task 5: 全量验证

**Files:**
- 无新增；只修验证中发现的问题。

- [ ] **Step 1: 跑全量测试**

```bash
make test
```

Expected: 输出 `Test run with ... tests` 且没有 `✘` / `error:`。

- [ ] **Step 2: 编译**

```bash
make build
```

Expected: `BUILD SUCCEEDED`。

- [ ] **Step 3: 手动检查设置页**

在模拟器或真机上：

1. 已登录 Kimi：账号页出现「Kimi Code 用量」，显示 5 小时 / 本周 / 本月中实际存在的窗口。
2. OpenCode 的「订阅用量」和「模型用量」外观、刷新、错误提示与改动前一致。
3. 退出 Kimi：Kimi 用量区消失；重新登录后自动出现并重新加载。
4. 断网或 token 失效：显示可读错误和「重试」，不清空已有行。

- [ ] **Step 4: 提交验证修复**

如手动检查发现问题，修复后：

```bash
git add -A
git commit -m "fix(kimi): polish usage section states"
```

## 实施调整

2026-12-11 实机反馈：Kimi 已登录但「Kimi Code 用量」没有出现。根因是
`KimiUsageSection` 先用 `KimiAuthStore.isLoggedIn` 决定是否渲染，条件为 false 时
整块不进入视图树。改为始终渲染 `SubscriptionUsageSection`；未登录时由
`KimiSubscriptionSource` 返回 `.unavailable`，显示「登录 Kimi 后可查看用量。」

## 后续调整：月度额度

2026-12-11 追加：Kimi Code `/usages` 没有月窗口。新增
`KimiMembershipUsageClient` 调 Kimi 桌面端同源的
`GetSubscriptionStats`，从 `subscriptionBalance.amountUsedRatio` 读本月；
`KimiSubscriptionSource` 优先会员接口，失败回退 coding `/usages`。
