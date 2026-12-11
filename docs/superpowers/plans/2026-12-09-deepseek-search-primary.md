# DeepSeek Search 主源接入 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 DeepSeek Search 接成智能搜索第一优先源，Exa / Parallel 依次兜底，让搜索在限流、超时、解析失败时仍能出结果。

**Architecture:** `Packages/DeepSeekTools` 新增纯 Foundation 的 `POST /v1/tools/search` 客户端与结果模型；App 侧新增 `DeepSeekSearchProvider` 把结果映射成现有 `SearchHit` / `FetchedPage`；`SearchGateway` 串行改为 DeepSeek → Exa → Parallel，无 DeepSeek Key 时行为与现状一致。DeepSeek 路径用 `need_content: true` 一次带回正文，免掉第二次 fetch。

**Tech Stack:** Swift 5 language mode、Foundation `URLSession`、swift-testing、XcodeGen。

**Spec:** `docs/superpowers/specs/2026-12-09-deepseek-search-primary-design.md`

## Global Constraints

- 部署目标 iOS 26.0；`DeepSeekTools` 包为 Foundation-only，Swift 语言模式 5。
- 不新增第三方依赖；不新增钥匙串条目，DeepSeek Key 复用 `com.fi2zz.feral.asr`。
- DeepSeek Key 未保存时不得请求 `api.deepseek.com`。
- 面向用户的中文文案留在 App 侧；包内只给结构化 `DeepSeekToolsError`。
- 搜索接口：`POST https://api.deepseek.com/v1/tools/search`，Bearer 鉴权；
  `count` 1–50，`need_content` 默认 false；成功返回 `results` 数组，无结果为 `[]`。
- 超时：DeepSeek 12 秒、不重试；Exa / Parallel 保持 MCP 25 秒。
- UI 折叠区继续显示 `snippet`；给模型的文本优先用 `summary`。
- 新增 App 源文件后跑 `make generate`；提交信息用 conventional commits。

## Review Focus

- `need_content: true` 返回超长正文：必须按 `maxCharacters` 截断，不能整段进 prompt。
- DeepSeek 返回合法 200 + 空 `results`：必须回退 Exa，不能当成错误终止。
- 没有 DeepSeek Key：第一次请求必须仍是 Exa，不能发一个注定 401 的请求。
- 历史消息里旧的 `searchSnapshot` JSON 没有 `summary`：解码不能丢命中项。
- `summary` 为空串或缺字段：给模型的文本要退回 `snippet`。

---

### Task 1: 包内 DeepSeek Search 客户端

**Files:**
- Create: `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekSearch.swift`
- Modify: `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekToolsError.swift:8-11`
- Modify: `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekToolsClient.swift:29-45`
- Create: `Packages/DeepSeekTools/Tests/DeepSeekToolsTests/DeepSeekSearchTests.swift`
- Modify: `Feral/Core/Voice/DeepSeekVoiceErrorText.swift:18-25`（补 `.search` 分支，保持 App 可编译）

**Interfaces:**
- Produces:
  - `public struct DeepSeekSearchResult: Sendable, Equatable`，字段：
    `title: String`、`url: String`、`snippet: String`、`summary: String`、`content: String`、
    `siteName: String?`、`date: String?`、`authority: Int?`、`rerankScore: Double?`。
  - `public extension DeepSeekToolsClient`：
    `func search(_ query: String, count: Int = 5, needContent: Bool = true) async throws -> [DeepSeekSearchResult]`
  - `DeepSeekToolsError.Feature.search`。

- [ ] **Step 1: 写失败测试**

新建 `Packages/DeepSeekTools/Tests/DeepSeekToolsTests/DeepSeekSearchTests.swift`，自带本地 URLProtocol（照抄 `DeepSeekAsrTests.swift` 的 `MockAsrURLProtocol` 模式，改名 `MockSearchURLProtocol`，静态 API 为 `respond(status:body:)` / `lastRequest` / `requests`）。

`MockSearchURLProtocol` 的 `respond` 实现：加锁清空 `requests`，把 handler 设为返回对应状态码与 `Data(body.utf8)`；`startLoading` 记录请求后回调。所有用例放进 `@Suite("DeepSeekSearch", .serialized)`，避免静态 handler 互相踩：

```swift
import Foundation
import Testing
@testable import DeepSeekTools

@Suite("DeepSeekSearch", .serialized)
struct DeepSeekSearchTests {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockSearchURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test("搜索请求带 query/count/ori_question/need_content")
    func searchRequestShape() async throws {
        MockSearchURLProtocol.respond(status: 200, body: #"{"results":[]}"#)
        let client = DeepSeekToolsClient(apiKey: "sk-test", session: session())

        _ = try await client.search("DeepSeek V4", count: 5, needContent: true)

        let request = try #require(MockSearchURLProtocol.lastRequest)
        #expect(request.url?.absoluteString == "https://api.deepseek.com/v1/tools/search")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let body = try #require(request.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["query"] as? String == "DeepSeek V4")
        #expect(object["count"] as? Int == 5)
        #expect(object["ori_question"] as? String == "DeepSeek V4")
        #expect(object["need_content"] as? Bool == true)
    }

    @Test("结果解码含 summary/content，null 字段容忍")
    func searchDecoding() async throws {
        MockSearchURLProtocol.respond(status: 200, body: """
        {"results":[
          {"rerank_score":2.4,"title":"T","url":"https://a.example","snippet":"S",
           "summary":"长摘要","content":"正文","site_name":null,"date":null,"authority":3}
        ]}
        """)
        let client = DeepSeekToolsClient(apiKey: "sk-test", session: session())

        let results = try await client.search("q")

        #expect(results.count == 1)
        #expect(results[0].summary == "长摘要")
        #expect(results[0].content == "正文")
        #expect(results[0].siteName == nil)
        #expect(results[0].authority == 3)
    }

    @Test("402 映射成搜索功能的结构化错误")
    func searchBillingError() async throws {
        MockSearchURLProtocol.respond(
            status: 402,
            body: #"{"error":{"message":"insufficient balance"}}"#
        )
        let client = DeepSeekToolsClient(apiKey: "sk-test", session: session())

        do {
            _ = try await client.search("q")
            Issue.record("应当抛错")
        } catch let error as DeepSeekToolsError {
            #expect(error.feature == .search)
            #expect(error.kind == .http)
            #expect(error.status == 402)
            #expect(error.message.contains("insufficient balance"))
        }
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `swift test --package-path Packages/DeepSeekTools --filter DeepSeekSearch`
Expected: 编译失败，提示 `search` / `.search` / `DeepSeekSearchResult` 不存在。

- [ ] **Step 3: 实现包内客户端**

`DeepSeekToolsError.Feature` 加 `case search`。

新增 `DeepSeekSearch.swift`（Foundation-only）：

- `public struct DeepSeekSearchResult: Sendable, Equatable`，字段同 Interfaces，显式 `public init`。
- `enum DeepSeekSearch`：
  - `static func endpoint(baseURL: URL) -> URL`：`baseURL.appendingPathComponent("v1/tools/search")`。
  - `static func search(apiKey:session:baseURL:query:count:needContent:) async throws -> [DeepSeekSearchResult]`。
- 请求：`POST`，`Authorization: Bearer <key>`，`Content-Type: application/json`，`timeoutInterval = 12`；
  JSON body 用 `JSONSerialization` 或 `Encodable` 写 `query` / `count` / `ori_question`（同 `query`）/
  `need_content`。
- 响应：非 200 抛 `DeepSeekToolsError(feature: .search, kind: .http, status:message:)`，
  `message` 从 `{"error":{"message":...}}` 提取；`data.count > 4 * 1024 * 1024` 抛 `.decoding`；
  解码失败抛 `.decoding`，`message` 带响应前 200 字符。
- 私有 wire 类型按 `rerank_score` / `site_name` 写 `CodingKeys`，可选字段缺失时给 `""` / `nil`。

`DeepSeekToolsClient` 加：

```swift
public func search(
    _ query: String,
    count: Int = 5,
    needContent: Bool = true
) async throws -> [DeepSeekSearchResult] {
    try await DeepSeekSearch.search(
        apiKey: apiKey, session: session, baseURL: baseURL,
        query: query, count: count, needContent: needContent
    )
}
```

`DeepSeekVoiceErrorText.reason(for:)` 补：

```swift
case .search:
    return searchReason(for: error)
```

并加私有 `searchReason`：`401` →「DeepSeek Key 无效或没有权限」，`402` →「DeepSeek 账户余额不足」，
`429` →「请求过多，稍后再试」，其余 `http` →「搜索请求失败（HTTP \(status)）」，
`.transport` →「搜索请求失败」，`.decoding` →「搜索结果解析失败」，`.server` / `.audio` →「搜索失败」。

- [ ] **Step 4: 跑测试确认通过**

Run: `swift test --package-path Packages/DeepSeekTools --filter DeepSeekSearch`
Expected: 3 个用例全部 PASS。

Run: `make build`
Expected: App 编译通过（验证 `.search` 分支齐全）。

- [ ] **Step 5: 提交**

```bash
git add Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekSearch.swift \
  Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekToolsError.swift \
  Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekToolsClient.swift \
  Packages/DeepSeekTools/Tests/DeepSeekToolsTests/DeepSeekSearchTests.swift \
  Feral/Core/Voice/DeepSeekVoiceErrorText.swift
git commit -m "feat(search): add DeepSeek search client to DeepSeekTools"
```

---

### Task 2: SearchHit 增加 summary，prompt 优先用长摘要

**Files:**
- Modify: `Feral/Core/Search/SearchModels.swift:4-16`
- Modify: `Feral/Core/Search/SearchPrompt.swift:5-13`
- Test: `FeralTests/AttachmentTests.swift:115-135`（扩展现有搜索用例）

**Interfaces:**
- Consumes: 无。
- Produces: `SearchHit.summary: String?`（默认 `nil`）；`SearchPrompt.resultsBlock` 用
  `hit.summary`（非空时）替代 `snippet`。

- [ ] **Step 1: 写失败测试**

在 `AttachmentTests.swift` 的搜索用例旁加：

```swift
@Test("旧搜索快照没有 summary 也能解码")
func searchSnapshotBackwardCompatible() throws {
    let raw = #"[{"id":"00000000-0000-0000-0000-000000000001","title":"标题","url":"https://example.com","snippet":"摘要"}]"#
    let hits = SearchSnapshotCodec.decode(raw)

    #expect(hits.count == 1)
    #expect(hits[0].summary == nil)
    #expect(hits[0].snippet == "摘要")
}

@Test("给模型的搜索结果优先用 summary")
func searchPromptPrefersSummary() {
    let block = SearchPrompt.resultsBlock([
        SearchHit(title: "标题", url: "https://example.com", snippet: "短摘要", summary: "长摘要"),
    ])

    #expect(block.contains("长摘要"))
    #expect(!block.contains("短摘要"))
}

@Test("summary 为空时退回 snippet")
func searchPromptFallsBackToSnippet() {
    let block = SearchPrompt.resultsBlock([
        SearchHit(title: "标题", url: "https://example.com", snippet: "短摘要", summary: ""),
    ])

    #expect(block.contains("短摘要"))
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `make test`
Expected: 编译失败，`SearchHit` 没有 `summary` 参数。

- [ ] **Step 3: 实现**

`SearchHit` 增加 `var summary: String?`，`init` 参数 `summary: String? = nil`（放在 `snippet` 之后，
保持现有调用点不改）。因为是可选字段，合成的 `Codable` 对旧 JSON 自动解码为 `nil`。

`SearchPrompt.resultsBlock` 里：

```swift
let body = (hit.summary?.isEmpty == false ? hit.summary! : hit.snippet)
if !body.isEmpty { lines.append(body) }
```

- [ ] **Step 4: 跑测试确认通过**

Run: `make test`
Expected: `AttachmentTests` 新用例 PASS，其余无回归。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Search/SearchModels.swift Feral/Core/Search/SearchPrompt.swift FeralTests/AttachmentTests.swift
git commit -m "feat(search): carry DeepSeek summary through SearchHit"
```

---

### Task 3: App 侧 DeepSeekSearchProvider

**Files:**
- Create: `Feral/Core/Search/DeepSeekSearchProvider.swift`
- Modify: `FeralTests/McpSearchTests.swift`（在同一 `.serialized` suite 内加用例，复用 `MockMcpURLProtocol`）

**Interfaces:**
- Consumes: `DeepSeekToolsClient.search(_:count:needContent:) -> [DeepSeekSearchResult]`（Task 1）。
- Produces:
  ```swift
  struct DeepSeekSearchProvider: Sendable {
      init(apiKey: String, session: URLSession = .shared)
      func search(
          _ query: String, limit: Int = 5,
          fetchCount: Int = 2, maxCharacters: Int = 3000
      ) async throws -> SearchBundle
  }
  ```

- [ ] **Step 1: 写失败测试**

在 `McpSearchTests.swift` 的 `McpSearchTests` suite 内加：

```swift
@Test("DeepSeek provider 映射 summary 与正文，正文按 maxCharacters 截断")
func deepSeekProviderMapsBundle() async throws {
    MockMcpURLProtocol.setHandler { _ in
        let body = try jsonData(["results": [
            ["title": "A", "url": "https://a.example", "snippet": "SA",
             "summary": "SUMA", "content": "正文A加长", "site_name": "站A", "authority": 3],
            ["title": "B", "url": "https://b.example", "snippet": "SB",
             "summary": "SUMB", "content": "正文B"],
            ["title": "C", "url": "https://c.example", "snippet": "SC",
             "summary": "SUMC", "content": ""],
        ]])
        return (httpOK(), body)
    }
    let provider = DeepSeekSearchProvider(apiKey: "sk-search", session: mockMCPSession())

    let bundle = try await provider.search("swift", limit: 5, fetchCount: 2, maxCharacters: 3)

    #expect(MockMcpURLProtocol.requests.first?.url?.host == "api.deepseek.com")
    #expect(bundle.hits.count == 3)
    #expect(bundle.hits[0].summary == "SUMA")
    #expect(bundle.hits[0].snippet == "SA")
    #expect(bundle.pages.map(\.url) == ["https://a.example", "https://b.example"])
    #expect(bundle.pages[0].text == "正文A")
}
```

**Review Focus 覆盖：** 超长正文截断（`maxCharacters`）；`content` 为空的结果不进 `pages`。

- [ ] **Step 2: 跑测试确认失败**

Run: `make test`
Expected: 编译失败，`DeepSeekSearchProvider` 不存在。

- [ ] **Step 3: 实现 provider**

新建 `Feral/Core/Search/DeepSeekSearchProvider.swift`：

```swift
import Foundation
import DeepSeekTools

struct DeepSeekSearchProvider: Sendable {
    private let client: DeepSeekToolsClient

    init(apiKey: String, session: URLSession = .shared) {
        client = DeepSeekToolsClient(apiKey: apiKey, session: session)
    }

    func search(
        _ query: String,
        limit: Int = 5,
        fetchCount: Int = 2,
        maxCharacters: Int = 3000
    ) async throws -> SearchBundle
}
```

实现：调用 `client.search(query, count: limit, needContent: true)`；`hits` 映射
`SearchHit(title:url:snippet:summary:)`；`pages` 取前 `fetchCount` 个 `content` 非空的，
`FetchedPage(url:, text: String(content.prefix(maxCharacters)))`；返回 `SearchBundle`。

- [ ] **Step 4: 跑测试确认通过**

Run: `make generate && make test`
Expected: 新用例 PASS。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Search/DeepSeekSearchProvider.swift FeralTests/McpSearchTests.swift
git commit -m "feat(search): add DeepSeek search provider"
```

（`Feral.xcodeproj` 是生成物、不入库，不要提交。）

---

### Task 4: 网关降级顺序与运行时接线

**Files:**
- Modify: `Feral/Core/Search/SearchGateway.swift:4-66`
- Modify: `Feral/Core/Runtime/FeralRuntime.swift:125-132`
- Modify: `FeralTests/McpSearchTests.swift`（加降级用例）

**Interfaces:**
- Consumes: `DeepSeekSearchProvider.search(_:limit:fetchCount:maxCharacters:)`（Task 3）。
- Produces:
  ```swift
  init(
      deepSeekKey: String? = nil,
      exaKey: String?,
      parallelKey: String?,
      session: URLSession = .shared,
      fetchCount: Int = 2,
      maxCharacters: Int = 3000
  )
  ```
  `search(_:limit:sessionID:)` 顺序：DeepSeek → Exa → Parallel。

- [ ] **Step 1: 写失败测试**

在 `McpSearchTests.swift` 加：

```swift
@Test("有 DeepSeek Key 时优先 DeepSeek，失败回退 Exa")
func gatewayPrefersDeepSeek() async throws {
    MockMcpURLProtocol.setHandler { request in
        guard request.url?.host == "api.deepseek.com" else {
            return (httpOK(), try jsonData(["result": [
                "content": [["type": "text", "text": exaSearchText]],
            ]]))
        }
        return (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!,
                Data("down".utf8))
    }
    let gateway = SearchGateway(
        deepSeekKey: "sk-search", exaKey: nil, parallelKey: nil, session: mockMCPSession()
    )

    let bundle = try await gateway.search("swift", sessionID: UUID())

    #expect(bundle.hits.first?.title == "First")
    #expect(MockMcpURLProtocol.requests.first?.url?.host == "api.deepseek.com")
}

@Test("没有 DeepSeek Key 时第一次请求仍是 Exa")
func gatewaySkipsDeepSeekWithoutKey() async throws {
    MockMcpURLProtocol.setHandler { _ in
        (httpOK(), try jsonData(["result": ["content": [["type": "text", "text": exaSearchText]]]]))
    }
    let gateway = SearchGateway(exaKey: nil, parallelKey: nil, session: mockMCPSession())

    _ = try await gateway.search("swift", sessionID: UUID())

    #expect(MockMcpURLProtocol.requests.first?.url?.host == "mcp.exa.ai")
}

@Test("DeepSeek 空结果回退 Exa")
func gatewayFallsBackOnEmptyDeepSeek() async throws {
    MockMcpURLProtocol.setHandler { request in
        guard request.url?.host == "api.deepseek.com" else {
            return (httpOK(), try jsonData(["result": [
                "content": [["type": "text", "text": exaSearchText]],
            ]]))
        }
        return (httpOK(), Data(#"{"results":[]}"#.utf8))
    }
    let gateway = SearchGateway(
        deepSeekKey: "sk-search", exaKey: nil, parallelKey: nil, session: mockMCPSession()
    )

    let bundle = try await gateway.search("swift", sessionID: UUID())

    #expect(bundle.hits.first?.title == "First")
}
```

**Review Focus 覆盖：** 无 Key 不发请求；200 空结果继续降级。

- [ ] **Step 2: 跑测试确认失败**

Run: `make test`
Expected: 编译失败，`SearchGateway` 没有 `deepSeekKey` 参数。

- [ ] **Step 3: 实现网关与接线**

`SearchGateway`：

- 加 `let deepSeekKey: String?` 与上述 init（`deepSeekKey` 放首位并给默认值，旧调用点不改）。
- `search` 顺序：
  1. 有 Key 时 `do { let bundle = try await deepSeek(key, query: query, limit: limit) }`；
     `!bundle.isEmpty` 直接返回；空结果 append `"DeepSeek：没有结果"`；
     `catch` append `"DeepSeek：\(DeepSeekVoiceErrorText.message(for: error))"`。
  2. 现有 Exa 分支，错误文案保持 `"Exa：没有结果或请求失败"`。
  3. 现有 Parallel 分支，行为与文案不变。
- 私有 `deepSeek(_ key:query:limit:) async throws -> SearchBundle`：构造
  `DeepSeekSearchProvider(apiKey: key, session: session)`，调
  `search(query, limit: limit, fetchCount: fetchCount, maxCharacters: maxCharacters)`，原样返回/抛出。

`FeralRuntime.search` 传：

```swift
deepSeekKey: DeepSeekVoiceKeyStore.savedKey(),
```

这是唯一的搜索装配点；子代理的只读 `web_search`（`WebSearchTool`）和主对话共用它，无需另改。

- [ ] **Step 4: 跑测试确认通过**

Run: `make test`
Expected: 全部 PASS，含原有 `Exa 失败时网关回退 Parallel`。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Search/SearchGateway.swift Feral/Core/Runtime/FeralRuntime.swift FeralTests/McpSearchTests.swift
git commit -m "feat(search): prefer DeepSeek and fall back to Exa/Parallel"
```

---

### Task 5: 设置文案、README 与全量验证

**Files:**
- Modify: `Feral/Features/Chat/SearchKeySection.swift:9-13`
- Modify: `Feral/Features/Chat/AsrKeySection.swift:27-30`
- Modify: `README.md`（「智能搜索」两处）

**Interfaces:**
- Consumes: 无。
- Produces: 无（文案）。

- [ ] **Step 1: 更新设置页文案**

`SearchKeySection` footer 改为：

> 保存了 DeepSeek Key 时优先用 DeepSeek 搜索，失败或没有结果再回退 Exa / Parallel。
> 不填 Key 走免 Key，具体额度以服务端为准；Key 只存钥匙串。

`AsrKeySection` footer 改为：

> 同一把 Key 用于语音识别、语音播报，也用于智能搜索；只存钥匙串，不进仓库。

- [ ] **Step 2: 更新 README**

「智能搜索」bullet 与专门小节改为：DeepSeek Search 第一优先（复用 DeepSeek 语音 Key，
按成功请求计费），Exa / Parallel 依次兜底；`need_content` 一次带回正文；搜索内容仍是外部数据，
回答附来源链接。

- [ ] **Step 3: 全量验证**

Run: `make test`
Expected: `Test run with` 无 `✘`，包与 App 用例全部通过。

- [ ] **Step 4: 手动冒烟（真机或模拟器）**

- 填好 DeepSeek Key，发一条需要联网的问题：折叠区是短摘要，回答带链接。
- 清掉 DeepSeek Key，再发一条：仍能搜到（走 Exa）。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/SearchKeySection.swift Feral/Features/Chat/AsrKeySection.swift README.md
git commit -m "docs(search): explain DeepSeek-first search order"
```
