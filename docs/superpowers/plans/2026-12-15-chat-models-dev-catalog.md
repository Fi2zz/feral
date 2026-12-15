# Chat 模型目录从 models.dev 拉取 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 本地 Chat 的模型清单改为从 models.dev 的 `opencode-go` provider 拉取，带磁盘缓存、离线兜底和动态目录接线。

**Architecture:** `ChatModelsDevMapper` 负责解析 models.dev 响应并过滤/映射成 `[ChatModel]`；`ChatModelCatalogClient` 负责 HTTP 和 ETag；`ChatModelCache` 把模型列表、拉取时间和 ETag 写到 Application Support；`ChatModelCatalog` 负责 24 小时 TTL 刷新、合并并发请求和更新线程安全快照。`ChatProvider` / `ChatLlmConfig` 读快照，Chat 视图观察 `ChatModelCatalog.shared`。

**Tech Stack:** iOS 26、SwiftUI、Observation、Swift Testing、URLSession + 自定义 `URLProtocol`。

**Spec:** `docs/superpowers/specs/2026-12-15-chat-models-dev-catalog-design.md`

## Global Constraints

- 数据源固定为 `https://models.dev/api.json` 的 `opencode-go` provider。
- 只保留 `status != "deprecated"` 的模型；不显示 `hy3`、`hy4-preview` 等废弃模型。
- 只支持 Chat Completions 和 Responses：`provider.npm == "@ai-sdk/openai"` → `.responses`；`nil` / `@ai-sdk/openai-compatible` → `.chat`；其他 npm（如 `@ai-sdk/anthropic`、`@ai-sdk/google`、未知值）不显示。
- `acceptsImages`：`modalities.input` 含 `"image"`；缺失 `modalities` 时退回 `attachment == true`。
- `reasoningEfforts`：取 `reasoning_options` 中 `type == "effort"` 的 `values` 与 `low/high/max` 的交集，按 `ReasoningEffort.allCases`（low、high、max）顺序；`toggle` / `budget_tokens` 不映射，`acceptsThinkingToggle` 保持 false。
- 默认模型固定为 `deepseek-v4.1-flash`，排在第一位；其余模型按 `id` 升序。
- 已知模型沿用 `ChatProviderProfile.openCodeGo.models` 里的中文备注；新模型备注格式：有上下文时 `"<N>K/M 上下文，<支持图片|纯文本>"`，上下文按 `>= 1_000_000` 取 `context / 1_000_000` 加 `M`，否则 `context / 1_000` 加 `K`；没有上下文时只写 `"支持图片"` 或 `"纯文本"`。
- 缓存有效期 `24 * 60 * 60` 秒；缓存目录默认 `Application Support/ChatModels/catalog.json`；缓存不可用或为空时用内置兜底清单（现有 20 个去掉 `hy3` / `hy4-preview`，共 18 个）。
- 不改远程模型目录、模型选择面板布局和 `ReasoningEffortStore` 的持久化 key。

## Review Focus

- models.dev 出现新的未知 `provider.npm`：应直接过滤掉，不能误判成 Chat。
- 单个模型缺 `name`、`modalities` 或 `reasoning_options`：不能拖垮整份目录；标题退回 id，图片能力退回 `attachment`，无档位为空数组。
- 缓存过期且 304：模型和 ETag 保持，`fetchedAt` 更新并写回缓存。
- 没有缓存且网络失败：保持内置兜底，不写空缓存文件。
- 并发两次刷新：只能发出一次网络请求。
- 刷新后当前选中的模型消失：`ChatProvider.resolvedModel` 退回 `deepseek-v4.1-flash`，`ChatRootView` 重启 runtime。

---

### Task 1: models.dev 解析、映射与 HTTP 客户端

**Files:**
- Modify: `Feral/Core/Runtime/ChatProvider.swift`（给 `ChatModel` 加 `Codable`；不改其他逻辑）
- Modify: `Feral/Core/Runtime/ChatLlmConfig.swift`（`ReasoningEffort` 加 `Codable`）
- Create: `Feral/Core/Runtime/ChatModelsDev.swift`
- Test: `FeralTests/ChatModelCatalogTests.swift`

**Interfaces:**
- Consumes: 现有 `ChatModel`、`ChatProviderProfile.openCodeGo.models`、`ReasoningEffort`。
- Produces:
  - `enum ChatModelCatalogError: Error, Equatable { case invalidResponse; case http(Int); case invalidPayload }`
  - `enum ChatModelCatalogFetchResult: Equatable, Sendable { case updated(models: [ChatModel], etag: String?); case notModified }`
  - `struct ChatModelCatalogClient: Sendable { static let endpoint: URL; init(session: URLSession = .shared); func fetch(etag: String?) async throws -> ChatModelCatalogFetchResult }`
  - `enum ChatModelsDevMapper { static let providerID = "opencode-go"; static let defaultModelID = "deepseek-v4.1-flash"; static func models(from data: Data) throws -> [ChatModel] }`
  - `ChatModel: Codable`；`ReasoningEffort: Codable`。
  - 测试辅助类型 `MockModelsDevURLProtocol`（在本任务测试文件内定义，Task 2 继续使用）。

- [ ] **Step 1: 写失败的映射与客户端测试**

创建 `FeralTests/ChatModelCatalogTests.swift`：

- `MockModelsDevURLProtocol`：`respond(status:headers:body:delay:)`、`fail(_:)`、`requests`、`lastRequest`；每次 `respond` / `fail` 清空 `requests`；`startLoading` 先记录 request，再按 delay 等待后返回响应或抛错。
- `mockSession()`：`URLSessionConfiguration.ephemeral` + `protocolClasses = [MockModelsDevURLProtocol.self]`。
- fixture `catalogJSON` 包含 `opencode-go.models`：
  - `deepseek-v4.1-flash`：name `"DeepSeek V4.1 Flash 1214"`、`attachment: true`、`modalities.input: ["text","image"]`、`reasoning_options: [{"type":"effort","values":["low","high","max"]}]`、`limit.context: 1000000`、无 `provider.npm`。
  - `grok-4.7`：name `"Grok 4.7"`、`modalities.input: ["text","image"]`、`reasoning_options: [{"type":"effort","values":["low","medium","high","xhigh"]}]`、`provider.npm: "@ai-sdk/openai"`。
  - `attachment-only`：name `"Attachment Only"`、`attachment: true`、无 `modalities`、`reasoning_options: []`、`limit.context: 128000`、无 npm。
  - `missing-name`：id `"missing-name"`、无 `name`、`attachment: false`、`modalities.input: ["text"]`、`limit.context: 262144`、无 npm。
  - `new-model`：name `"New Model"`、`modalities.input: ["text"]`、`reasoning_options: [{"type":"toggle"}]`、`limit.context: 262144`、无 npm。
  - `deprecated-model`：`status: "deprecated"`。
  - `claude-model`：`provider.npm: "@ai-sdk/anthropic"`。
  - `unknown-model`：`provider.npm: "@ai-sdk/unknown"`。
  - 另加一个顶层 `"other-provider"` 的模型，验证只解析 `opencode-go`。

测试用例：

```swift
@Test("只保留非废弃的 Chat/Responses 模型并映射能力")
func mapsModelsDevPayload() throws {
    let models = try ChatModelsDevMapper.models(from: Data(catalogJSON.utf8))
    #expect(models.map(\.id) == [
        "deepseek-v4.1-flash", "attachment-only", "grok-4.7", "missing-name", "new-model",
    ])
    let deepseek = try #require(models.first { $0.id == "deepseek-v4.1-flash" })
    #expect(deepseek.title == "DeepSeek V4.1 Flash 1214")
    #expect(deepseek.note == "默认，快且省，支持图片")
    #expect(deepseek.apiStyle == .chat)
    #expect(deepseek.reasoningEfforts == [.low, .high, .max])
    #expect(deepseek.acceptsImages)

    let grok = try #require(models.first { $0.id == "grok-4.7" })
    #expect(grok.apiStyle == .responses)
    #expect(grok.reasoningEfforts == [.low, .high])
    #expect(grok.note == "xAI 前沿，Responses")

    let attachment = try #require(models.first { $0.id == "attachment-only" })
    #expect(attachment.acceptsImages)
    #expect(attachment.note == "128K 上下文，支持图片")

    let missing = try #require(models.first { $0.id == "missing-name" })
    #expect(missing.title == "missing-name")
    #expect(missing.note == "262K 上下文，纯文本")
    #expect(missing.reasoningEfforts.isEmpty)

    let new = try #require(models.first { $0.id == "new-model" })
    #expect(new.apiStyle == .chat)
    #expect(new.reasoningEfforts.isEmpty)
}

@Test("客户端发送 ETag 请求并识别 304")
func clientUsesETagAndHandlesNotModified() async throws {
    MockModelsDevURLProtocol.respond(status: 304, body: "")
    let result = try await ChatModelCatalogClient(session: mockSession()).fetch(etag: "\"etag-1\"")
    #expect(result == .notModified)
    let request = try #require(MockModelsDevURLProtocol.lastRequest)
    #expect(request.url == ChatModelCatalogClient.endpoint)
    #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"etag-1\"")
}

@Test("客户端解析 200 响应并带出 ETag")
func clientParsesUpdatedPayload() async throws {
    MockModelsDevURLProtocol.respond(
        status: 200,
        headers: ["ETag": "\"etag-2\""],
        body: catalogJSON
    )
    let result = try await ChatModelCatalogClient(session: mockSession()).fetch(etag: nil)
    guard case .updated(let models, let etag) = result else {
        Issue.record("应返回 updated")
        return
    }
    #expect(models.map(\.id).contains("deepseek-v4.1-flash"))
    #expect(etag == "\"etag-2\"")
}

@Test("坏响应或缺少 provider 抛出 invalidPayload")
func clientRejectsInvalidPayload() async throws {
    MockModelsDevURLProtocol.respond(status: 200, body: "{}")
    do {
        _ = try await ChatModelCatalogClient(session: mockSession()).fetch(etag: nil)
        Issue.record("应当抛错")
    } catch {
        #expect(error as? ChatModelCatalogError == .invalidPayload)
    }
}
```

- [ ] **Step 2: 跑测试确认编译失败**

Run:

```bash
make generate
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatModelCatalogTests
```

Expected: FAIL，编译报 `ChatModelsDevMapper` / `ChatModelCatalogClient` / `ChatModelCatalogError` 未定义。

- [ ] **Step 3: 给 `ChatModel` / `ReasoningEffort` 补 Codable**

在 `Feral/Core/Runtime/ChatLlmConfig.swift` 把枚举声明改为：

```swift
enum ReasoningEffort: String, CaseIterable, Sendable, Codable {
```

在 `Feral/Core/Runtime/ChatProvider.swift` 给 `ChatModel` 加扩展实现 Codable，保留现有 memberwise init：

```swift
extension ChatModel: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, title, note, apiStyle, reasoningEfforts, acceptsThinkingToggle, acceptsImages
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        let apiRaw = try container.decodeIfPresent(String.self, forKey: .apiStyle) ?? "chat"
        apiStyle = LlmApiStyle(rawValue: apiRaw) ?? .chat
        reasoningEfforts = try container.decodeIfPresent([ReasoningEffort].self, forKey: .reasoningEfforts) ?? []
        acceptsThinkingToggle = try container.decodeIfPresent(Bool.self, forKey: .acceptsThinkingToggle) ?? false
        acceptsImages = try container.decodeIfPresent(Bool.self, forKey: .acceptsImages) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(note, forKey: .note)
        try container.encode(apiStyle.rawValue, forKey: .apiStyle)
        try container.encode(reasoningEfforts, forKey: .reasoningEfforts)
        try container.encode(acceptsThinkingToggle, forKey: .acceptsThinkingToggle)
        try container.encode(acceptsImages, forKey: .acceptsImages)
    }
}
```

- [ ] **Step 4: 实现 `ChatModelsDev.swift`**

创建 `Feral/Core/Runtime/ChatModelsDev.swift`：

- 定义 `ChatModelCatalogError`、`ChatModelCatalogFetchResult`、`ChatModelCatalogClient`、`ChatModelsDevMapper`。
- 私有 Decodable：顶层只按 CodingKey `"opencode-go"` 解出 provider；provider 里是 `models: [String: RawModel]`；`RawModel` 字段全部可选并用 `try?` 解码，避免单个字段坏掉拖垮整份目录。字段对应：
  - `id`、`name`、`attachment`、`status`
  - `modalities.input`、`reasoning_options`（`type` / `values`）、`limit.context`
  - `provider.npm`
- `ChatModelCatalogClient.fetch(etag:)`：
  - 构造 GET 请求，超时 30 秒；设置 `Accept: application/json`；`etag` 非空时设置 `If-None-Match`。
  - 非 `HTTPURLResponse` 抛 `.invalidResponse`；304 返回 `.notModified`；非 200 抛 `.http(statusCode)`；200 调 `ChatModelsDevMapper.models(from:)` 并取响应头 `ETag` 返回 `.updated(models:etag:)`。
- `ChatModelsDevMapper.models(from data:)`：
  - decode 失败或映射结果为空抛 `.invalidPayload`。
  - 过滤 `status?.lowercased() == "deprecated"`。
  - `apiStyle(forNpm:)`：`nil`/空/`@ai-sdk/openai-compatible` → `.chat`；`@ai-sdk/openai` → `.responses`；其他 → `nil`（过滤）。
  - `title`：`name` 去首尾空白后非空才用，否则用 `id`。
  - `acceptsImages`：`modalities?.input?.contains("image") ?? attachment ?? false`。
  - `reasoningEfforts`：只取 `type == "effort"` 选项的 `values`，用 `ReasoningEffort.allCases.filter { values.contains($0.rawValue) }` 生成。
  - 备注：`curatedNotes` 来自 `ChatProviderProfile.openCodeGo.models` 的 `id -> note`；没有则按 Global Constraints 的规则生成。
  - 排序：默认 id 在首位（如果存在），其余按 id 升序。

- [ ] **Step 5: 跑测试确认通过**

Run:

```bash
make generate
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatModelCatalogTests
```

Expected: PASS。

- [ ] **Step 6: 提交**

```bash
git add \
  Feral/Core/Runtime/ChatProvider.swift \
  Feral/Core/Runtime/ChatLlmConfig.swift \
  Feral/Core/Runtime/ChatModelsDev.swift \
  FeralTests/ChatModelCatalogTests.swift
git commit -m "feat(chat): fetch and map models.dev catalog"
```

---

### Task 2: 缓存、快照与刷新目录

**Files:**
- Create: `Feral/Core/Runtime/ChatModelCache.swift`
- Create: `Feral/Core/Runtime/ChatModelCatalog.swift`
- Modify: `FeralTests/ChatModelCatalogTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `ChatModelCatalogClient`、`ChatModelCatalogFetchResult`、`ChatModelsDevMapper`、`ChatModel` Codable。
- Produces:
  - `struct ChatModelCache: Sendable`：
    - `struct Stored: Codable, Equatable, Sendable { var models: [ChatModel]; var fetchedAt: Date; var etag: String? }`
    - `static var defaultRoot: URL`（Application Support/ChatModels）
    - `let root: URL`；`init(root: URL = Self.defaultRoot)`
    - `func load() -> Stored?`（读 `catalog.json`，解码失败或 `models.isEmpty` 返回 nil）
    - `func save(_ stored: Stored)`（创建目录、原子写，失败静默）
  - `final class ChatModelSnapshot: @unchecked Sendable`：
    - `static let shared: ChatModelSnapshot`（初始值：缓存 `models`，否则 `ChatProviderProfile.openCodeGo.models`）
    - `init(initial: [ChatModel] = [])`
    - `var models: [ChatModel] { get }`（NSLock 保护）
    - `func replace(_ models: [ChatModel])`
  - `@MainActor @Observable final class ChatModelCatalog`：
    - `static let shared: ChatModelCatalog`
    - `static let cacheTTL: TimeInterval = 24 * 60 * 60`
    - `private(set) var models: [ChatModel]`
    - `private(set) var fetchedAt: Date?`
    - `private(set) var isRefreshing: Bool`
    - `init(cache: ChatModelCache = .init(), client: ChatModelCatalogClient = .init(), snapshot: ChatModelSnapshot = .shared, now: @escaping () -> Date = Date.init, fallback: [ChatModel] = ChatProviderProfile.openCodeGo.models)`
    - `func refreshIfNeeded() async`：缓存未过期直接返回，否则调 `refresh()`。
    - `func refresh() async`：已有刷新任务则等待同一个任务；否则启动一次刷新，成功更新 `models` / `fetchedAt` / ETag 并写缓存和 `snapshot.replace`；304 只更新 `fetchedAt` 并写缓存；任何错误静默保留现状。
    - 测试需要能观察传入的 `snapshot`，构造器保存该引用即可。

- [ ] **Step 1: 在测试文件追加缓存 / TTL / 失败测试**

在 `FeralTests/ChatModelCatalogTests.swift` 增加临时目录辅助函数和以下用例：

```swift
@MainActor
@Test("刷新后写缓存，24 小时内新实例直接用缓存")
func cachesFreshCatalog() async throws {
    let root = temporaryCacheRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = ChatModelCache(root: root)
    let now = Date(timeIntervalSince1970: 1_000_000)
    MockModelsDevURLProtocol.respond(
        status: 200,
        headers: ["ETag": "\"etag-1\""],
        body: catalogJSON
    )
    let snapshot = ChatModelSnapshot()
    let catalog = ChatModelCatalog(
        cache: cache,
        client: ChatModelCatalogClient(session: mockSession()),
        snapshot: snapshot,
        now: { now }
    )
    await catalog.refreshIfNeeded()
    #expect(MockModelsDevURLProtocol.requests.count == 1)
    #expect(snapshot.models == catalog.models)
    let stored = try #require(cache.load())
    #expect(stored.models == catalog.models)
    #expect(stored.fetchedAt == now)
    #expect(stored.etag == "\"etag-1\"")

    MockModelsDevURLProtocol.respond(status: 500, body: "")
    let reopened = ChatModelCatalog(
        cache: ChatModelCache(root: root),
        client: ChatModelCatalogClient(session: mockSession()),
        snapshot: ChatModelSnapshot(),
        now: { now.addingTimeInterval(3600) }
    )
    await reopened.refreshIfNeeded()
    #expect(MockModelsDevURLProtocol.requests.isEmpty)
    #expect(reopened.models == catalog.models)
}

@MainActor
@Test("缓存过期带 If-None-Match，304 只更新 fetchedAt")
func staleCacheRevalidatesWithETag() async throws {
    let root = temporaryCacheRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = ChatModelCache(root: root)
    let old = Date(timeIntervalSince1970: 1_000_000)
    let oldModels = [ChatModel(id: "old", title: "Old", note: "旧模型")]
    cache.save(.init(models: oldModels, fetchedAt: old, etag: "\"etag-1\""))
    let later = old.addingTimeInterval(ChatModelCatalog.cacheTTL + 60)
    MockModelsDevURLProtocol.respond(status: 304, body: "")
    let catalog = ChatModelCatalog(
        cache: cache,
        client: ChatModelCatalogClient(session: mockSession()),
        snapshot: ChatModelSnapshot(),
        now: { later }
    )
    await catalog.refreshIfNeeded()
    let request = try #require(MockModelsDevURLProtocol.lastRequest)
    #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"etag-1\"")
    #expect(catalog.models == oldModels)
    let stored = try #require(cache.load())
    #expect(stored.models == oldModels)
    #expect(stored.fetchedAt == later)
    #expect(stored.etag == "\"etag-1\"")
}

@MainActor
@Test("网络失败保留旧缓存，无缓存时退回内置清单且不写空缓存")
func refreshFailureKeepsFallbackOrCache() async throws {
    let root = temporaryCacheRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = ChatModelCache(root: root)
    let old = Date(timeIntervalSince1970: 1_000_000)
    let oldModels = [ChatModel(id: "old", title: "Old", note: "旧模型")]
    cache.save(.init(models: oldModels, fetchedAt: old, etag: "\"etag-1\""))
    MockModelsDevURLProtocol.fail(URLError(.notConnectedToInternet))
    let catalog = ChatModelCatalog(
        cache: cache,
        client: ChatModelCatalogClient(session: mockSession()),
        snapshot: ChatModelSnapshot(),
        now: { old.addingTimeInterval(ChatModelCatalog.cacheTTL + 60) }
    )
    await catalog.refreshIfNeeded()
    #expect(catalog.models == oldModels)
    #expect(cache.load()?.fetchedAt == old)

    let emptyRoot = temporaryCacheRoot()
    defer { try? FileManager.default.removeItem(at: emptyRoot) }
    let emptyCache = ChatModelCache(root: emptyRoot)
    MockModelsDevURLProtocol.fail(URLError(.notConnectedToInternet))
    let fallback = ChatModelCatalog(
        cache: emptyCache,
        client: ChatModelCatalogClient(session: mockSession()),
        snapshot: ChatModelSnapshot(),
        now: { old }
    )
    #expect(fallback.models == ChatProviderProfile.openCodeGo.models)
    await fallback.refreshIfNeeded()
    #expect(fallback.models == ChatProviderProfile.openCodeGo.models)
    #expect(emptyCache.load() == nil)
}

@MainActor
@Test("并发刷新合并为一次请求")
func coalescesConcurrentRefreshes() async throws {
    let root = temporaryCacheRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    MockModelsDevURLProtocol.respond(status: 200, body: catalogJSON, delay: 0.2)
    let catalog = ChatModelCatalog(
        cache: ChatModelCache(root: root),
        client: ChatModelCatalogClient(session: mockSession()),
        snapshot: ChatModelSnapshot(),
        now: { Date(timeIntervalSince1970: 1_000_000) }
    )
    let first = _Concurrency.Task { await catalog.refresh() }
    let second = _Concurrency.Task { await catalog.refresh() }
    await first.value
    await second.value
    #expect(MockModelsDevURLProtocol.requests.count == 1)
}
```

- [ ] **Step 2: 跑测试确认编译失败**

Run:

```bash
make generate
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatModelCatalogTests
```

Expected: FAIL，编译报 `ChatModelCache` / `ChatModelCatalog` / `ChatModelSnapshot` 未定义。

- [ ] **Step 3: 实现 `ChatModelCache.swift`**

创建 `Feral/Core/Runtime/ChatModelCache.swift`，用 `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first` 拼 `ChatModels` 目录；`load()` 读该目录下 `catalog.json` 并解码 `Stored`，空模型或解码失败返回 nil；`save(_:)` 原子写，失败忽略。读写模式与 `RemoteCache` 一致。

- [ ] **Step 4: 实现 `ChatModelCatalog.swift`**

创建 `Feral/Core/Runtime/ChatModelCatalog.swift`：

- `ChatModelSnapshot` 用 `NSLock` 保护 `storage: [ChatModel]`；`shared` 初始值读 `ChatModelCache().load()?.models ?? ChatProviderProfile.openCodeGo.models`。
- `ChatModelCatalog`：
  - init 读 `cache.load()`；有缓存用缓存 `models` / `fetchedAt` / `etag`，否则用 `fallback`，`fetchedAt` / `etag` 为 nil；同时 `snapshot.replace(models)`。
  - `refreshIfNeeded()` 判断 `fetchedAt` 距今 `< cacheTTL` 则返回，否则 `await refresh()`。
  - `refresh()` 用 `private var refreshTask: Task<Void, Never>?` 合并并发调用；执行 `performRefresh()`，完成后清空 task 和 `isRefreshing`。
  - `performRefresh()` 调 `client.fetch(etag: etag)`：`.updated` 更新模型、时间、etag、snapshot 并写缓存；`.notModified` 只更新时间并写缓存；catch 忽略。
  - 注意 `@MainActor @Observable` 需要 `import Observation`。

- [ ] **Step 5: 跑测试确认通过**

Run:

```bash
make generate
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatModelCatalogTests
```

Expected: PASS。

- [ ] **Step 6: 提交**

```bash
git add \
  Feral/Core/Runtime/ChatModelCache.swift \
  Feral/Core/Runtime/ChatModelCatalog.swift \
  FeralTests/ChatModelCatalogTests.swift
git commit -m "feat(chat): cache and refresh models.dev catalog"
```

---

### Task 3: 接入 Chat 提供商、配置与视图

**Files:**
- Modify: `Feral/Core/Runtime/ChatProvider.swift`
- Modify: `Feral/Features/Chat/ChatRootView.swift`
- Modify: `Feral/Core/Composer/ChatComposerHost.swift`
- Modify: `Feral/Features/Chat/ChatView.swift`
- Modify: `Feral/Features/Chat/ConversationListView.swift`
- Modify: `FeralTests/ChatProviderTests.swift`

**Interfaces:**
- Consumes: Task 2 的 `ChatModelSnapshot.shared`、`ChatModelCatalog.shared`、`ChatModelCache`/`ChatModelCatalog`。
- Produces:
  - `ChatProviderProfile.openCodeGo.models` 作为内置兜底清单，移除 `hy3`、`hy4-preview`（剩 18 个）。
  - `ChatProvider.defaultModelID = "deepseek-v4.1-flash"`
  - `ChatProvider.models: [ChatModel]` 改为返回 `ChatModelSnapshot.shared.models`。
  - `ChatProvider.fallbackModels: [ChatModel]` 返回 `profile.models`。
  - `ChatProvider.resolvedModel(id: String?, in models: [ChatModel]) -> ChatModel`：按 id 找，找不到退 `defaultModelID`，再退 `models.first`，最后退 `profile.models[0]`。
  - `ChatProvider.fallbackModel` 使用当前目录的 `resolvedModel(id: nil, in: models)`。
  - `ChatComposerHost` 新增 `var allowsImages = true`，`imagesAllowed = allowsAttachments && allowsImages`；`ChatView` / `ConversationListView` 传入 `selectedModel.acceptsImages`。

- [ ] **Step 1: 更新 `ChatProviderTests`（先失败）**

在 `FeralTests/ChatProviderTests.swift`：

- `modelCatalog` 改为断言 `ChatProvider.openCodeGo.fallbackModels.map(\.id)`，列表为现有 20 个去掉 `hy3`、`hy4-preview`：
  `deepseek-v4.1-flash`, `deepseek-v4-pro`, `glm-5.3`, `glm-5.3-flash`, `glm-5.4`, `grok-4.7`, `gpt-5.6-luna`, `gpt-6-luna`, `hy4`, `hy4-flash`, `kimi-k3`, `kimi-k3.1-pro`, `longcat-2.5`, `mimo-v2.6-flash`, `mimo-v2.6-pro`, `minimax-m3.1-flash`, `minimax-m4`, `step-5`。
- `apiStylePerModel`、`reasoningEffortsPerModel`、`imageCapability` 循环改为 `ChatProvider.openCodeGo.fallbackModels`；`imageCapability` 的 `textOnly` 改为 `["deepseek-v4-pro", "glm-5.3"]`。
- `openCodeGoProfile` 保持 `ChatProvider.openCodeGo.fallbackModel.id == "deepseek-v4.1-flash"`。
- 新增用例：

```swift
@Test("当前目录里没有已存模型时退回默认模型")
func resolvesMissingModelToDefault() {
    let provider = ChatProvider.openCodeGo
    let models = provider.fallbackModels
    #expect(provider.resolvedModel(id: "glm-5.4", in: models).id == "glm-5.4")
    #expect(provider.resolvedModel(id: "gone", in: models).id == "deepseek-v4.1-flash")
    #expect(provider.resolvedModel(id: nil, in: models).id == "deepseek-v4.1-flash")
}

@Test("提供商模型列表读取目录快照")
func providerModelsReadSnapshot() {
    #expect(ChatProvider.openCodeGo.models == ChatModelSnapshot.shared.models)
}
```

- [ ] **Step 2: 跑测试确认失败**

Run:

```bash
make generate
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatProviderTests
```

Expected: FAIL，编译报 `fallbackModels` / `resolvedModel` / `ChatModelSnapshot` 未定义。

- [ ] **Step 3: 修改 `ChatProvider.swift`**

- 从 `ChatProviderProfile.openCodeGo.models` 删除 `hy3` 与 `hy4-preview` 两个 `ChatModel` 条目。
- `ChatProvider` 增加 `static let defaultModelID = "deepseek-v4.1-flash"`。
- `var models: [ChatModel] { ChatModelSnapshot.shared.models }`（只有 OpenCode Go 一家）。
- `var fallbackModels: [ChatModel] { profile.models }`。
- 增加 `func resolvedModel(id: String?, in models: [ChatModel]) -> ChatModel` 按接口实现。
- `var fallbackModel: ChatModel { resolvedModel(id: nil, in: models) }`。
- `ChatModelStore.selected` 仍从 `provider.models` 找存储 id，否则返回 `provider.fallbackModel`。

- [ ] **Step 4: 接入视图与输入框**

`Feral/Features/Chat/ChatRootView.swift`：

- `@State private var catalog = ChatModelCatalog.shared`。
- 将 `pickedModel` 改为 `@State private var selectedModelID = ChatModelStore.selected(provider: ChatProviderStore.selected()).id`。
- 计算属性 `private var selectedModel: ChatModel { ChatProviderStore.selected().resolvedModel(id: selectedModelID, in: catalog.models) }`。
- `ConversationListView(selectedModel: selectedModel, ...)`；`ChatView(models: catalog.models, selectedModel: selectedModel, ...)`。
- 对 `NavigationStack` 加：
  - `.task { await catalog.refreshIfNeeded() }`
  - `.onChange(of: catalog.models) { old, new in let provider = ChatProviderStore.selected(); if provider.resolvedModel(id: selectedModelID, in: old) != provider.resolvedModel(id: selectedModelID, in: new) { runtime.restart() } }`
- `pickModel(_ model:)` 改为保存 `ChatModelStore.save`、设置 `selectedModelID = model.id`、`runtime.restart()`。

`Feral/Core/Composer/ChatComposerHost.swift`：

- 在 `allowsAttachments` 附近增加 `var allowsImages = true`。
- `imagesAllowed` 改为 `allowsAttachments && allowsImages`。

`Feral/Features/Chat/ChatView.swift` 与 `Feral/Features/Chat/ConversationListView.swift`：

- 两处 `ChatComposerHost(...)` 调用传入 `allowsImages: selectedModel.acceptsImages`。

- [ ] **Step 5: 构建并跑测试**

Run:

```bash
make build
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatModelCatalogTests \
  -only-testing:FeralTests/ChatProviderTests \
  -only-testing:FeralUITests/ModelPickerUITests
```

Expected: `make build` 成功；三个测试套件全部 PASS。

- [ ] **Step 6: 提交**

```bash
git add \
  Feral/Core/Runtime/ChatProvider.swift \
  Feral/Features/Chat/ChatRootView.swift \
  Feral/Core/Composer/ChatComposerHost.swift \
  Feral/Features/Chat/ChatView.swift \
  Feral/Features/Chat/ConversationListView.swift \
  FeralTests/ChatProviderTests.swift
git commit -m "feat(chat): use models.dev catalog in chat UI"
```

---

## 验证清单

- [ ] `ChatModelCatalogTests` 覆盖：映射/过滤、ETag/304、TTL 缓存命中、失败保留缓存、无缓存兜底、并发合并。
- [ ] `ChatProviderTests` 覆盖：兜底清单不含废弃模型、缺省模型回退、provider 读取快照。
- [ ] `make build` 通过。
- [ ] `ModelPickerUITests` 通过：模型面板仍能打开并选中 `DeepSeek V4 Pro`。
