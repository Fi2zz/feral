# OpenCode Go 用量信息 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在设置页增加「用量」区，显示 OpenCode Go 订阅的 5 小时 / 本周 / 本月额度。

**Architecture:** 新增一个可注入 `URLSession` 的 `OpenCodeUsageClient` 负责取凭据、请求 `/zen/go/v1/usage`、解码百分比；新增 `OpenCodeUsageSection` 只负责展示加载/成功/未登录/失败四态，并插入 `SettingSheet` 的 Form。

**Tech Stack:** Swift 5、SwiftUI、Foundation、Swift Testing、XcodeGen。

**Spec:** `docs/superpowers/specs/2026-12-04-opencode-usage-design.md`

## Global Constraints

- iOS 26，SwiftUI + Swift Testing，沿用现有中文文案风格。
- 用量只在内存里，不落库。
- 请求必须带 `User-Agent: Feral/0.1.0`；否则端点可能返回 403。
- 接口只返回百分比，不显示美元金额。
- 不修改聊天请求链路。
- 只读展示，不提供订阅、充值或跳转控制台的操作。

## Review Focus

- **响应结构漂移**：`usage.rolling` / `weekly` / `monthly` 改名或缺失时，不能整页报错；窗口按可选解码，缺哪档就不显示哪行。
- **凭据失效**：OAuth access token 过期或 API Key 被撤销时，401/403 要提示重新登录，不能显示成网络错误。
- **没有凭据**：未登录且没手动 Key 时显示引导文案，不能一直转圈。
- **网络失败**：超时、断网、坏 JSON 要有可读原因和「重试」，不能崩。
- **百分比异常**：服务端给负数或超过 100 时，进度条要裁剪到 0–100。

---

### Task 1: 用量模型与客户端

**Files:**
- Create: `Feral/Core/Runtime/OpenCodeUsage.swift`
- Modify: `Feral/Core/Runtime/ChatKeyStore.swift`
- Test: `FeralTests/OpenCodeUsageTests.swift`

**Interfaces:**
- Consumes: `ChatKeyStore`、`OpenCodeAuth.shared.validAccessToken()`。
- Produces:
  - `struct OpenCodeUsage: Decodable, Equatable, Sendable`
  - `OpenCodeUsage.Window`：`status: String`、`percent: Double`、`resetsAt: Date`、`clampedPercent: Double`、`fraction: Double`
  - `OpenCodeUsageClient`：`init(session: URLSession = .shared)`、`func fetch() async throws -> OpenCodeUsage`、`func fetch(token: String) async throws -> OpenCodeUsage`
  - `enum OpenCodeUsageError: LocalizedError, Equatable`：`notSignedIn`、`unauthorized`、`http(Int)`、`invalidResponse`、`transport(String)`

- [ ] **Step 1: Write the failing tests**

Create `FeralTests/OpenCodeUsageTests.swift`:

```swift
import Foundation
import Testing

@testable import Feral

/// 拦截用量请求：记录最终 URLRequest，按用例返回预设状态码与响应体。
final class MockUsageURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var captured: [URLRequest] = []

    static var lastRequest: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return captured.last
    }

    static func respond(status: Int, body: String) {
        lock.lock()
        defer { lock.unlock() }
        captured = []
        handler = { request in
            let response = HTTPURLResponse(
                url: request.url ?? OpenCodeUsageClient.endpoint,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(body.utf8))
        }
    }

    static func fail(_ error: Error) {
        lock.lock()
        defer { lock.unlock() }
        captured = []
        handler = { _ in throw error }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            Self.lock.lock()
            Self.captured.append(request)
            Self.lock.unlock()
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func mockUsageSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockUsageURLProtocol.self]
    return URLSession(configuration: configuration)
}

private func usageClient() -> OpenCodeUsageClient {
    OpenCodeUsageClient(session: mockUsageSession())
}

private let fullUsageBody = #"""
{"usage":{
  "rolling":{"status":"ok","percent":5,"resetsAt":"2026-09-10T22:28:25.778Z"},
  "weekly":{"status":"ok","percent":2,"resetsAt":"2026-09-14T00:00:00.778Z"},
  "monthly":{"status":"ok","percent":7,"resetsAt":"2026-09-30T23:29:32.778Z"}
}}
"""#

@Suite("OpenCode Go 用量", .serialized)
struct OpenCodeUsageTests {
    @Test("完整响应解出三档百分比和重置时间")
    func decodesAllWindows() async throws {
        MockUsageURLProtocol.respond(status: 200, body: fullUsageBody)

        let usage = try await usageClient().fetch(token: "sk-test")

        #expect(usage.rolling?.status == "ok")
        #expect(usage.rolling?.percent == 5)
        #expect(usage.rolling?.fraction == 0.05)
        #expect(usage.weekly?.percent == 2)
        #expect(usage.monthly?.percent == 7)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expected = try #require(formatter.date(from: "2026-09-10T22:28:25.778Z"))
        let actual = try #require(usage.rolling?.resetsAt)
        #expect(abs(actual.timeIntervalSince(expected)) < 0.001)
    }

    @Test("缺 monthly 只解出两档，不报错")
    func decodesWithoutMonthly() async throws {
        MockUsageURLProtocol.respond(
            status: 200,
            body: #"{"usage":{"rolling":{"status":"ok","percent":1,"resetsAt":"2026-09-10T22:28:25.778Z"},"weekly":{"status":"ok","percent":2,"resetsAt":"2026-09-14T00:00:00Z"}}}"#
        )

        let usage = try await usageClient().fetch(token: "sk-test")

        #expect(usage.rolling?.percent == 1)
        #expect(usage.weekly?.percent == 2)
        #expect(usage.monthly == nil)
    }

    @Test("resetsAt 不带毫秒也能解")
    func decodesWithoutFractionalSeconds() async throws {
        MockUsageURLProtocol.respond(
            status: 200,
            body: #"{"usage":{"rolling":{"status":"ok","percent":1,"resetsAt":"2026-09-14T00:00:00Z"}}}"#
        )

        let usage = try await usageClient().fetch(token: "sk-test")

        #expect(usage.rolling?.resetsAt != nil)
    }

    @Test("请求 URL、方法、鉴权和 UA 都对")
    func sendsExpectedRequest() async throws {
        MockUsageURLProtocol.respond(status: 200, body: fullUsageBody)

        _ = try await usageClient().fetch(token: "sk-test")

        let request = try #require(MockUsageURLProtocol.lastRequest)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://opencode.ai/zen/go/v1/usage")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Feral/0.1.0")
    }

    @Test("401 映射为 unauthorized，并提示重新登录")
    func mapsUnauthorized() async throws {
        MockUsageURLProtocol.respond(status: 401, body: "")

        do {
            _ = try await usageClient().fetch(token: "bad")
            Issue.record("应当抛错")
        } catch let error as OpenCodeUsageError {
            #expect(error == .unauthorized)
            #expect(error.errorDescription?.contains("重新登录") == true)
        }
    }

    @Test("403 也按凭据失效处理")
    func mapsForbidden() async throws {
        MockUsageURLProtocol.respond(status: 403, body: "")

        do {
            _ = try await usageClient().fetch(token: "bad")
            Issue.record("应当抛错")
        } catch let error as OpenCodeUsageError {
            #expect(error == .unauthorized)
        }
    }

    @Test("其它非 200 带上状态码")
    func mapsHTTPStatus() async throws {
        MockUsageURLProtocol.respond(status: 500, body: "")

        do {
            _ = try await usageClient().fetch(token: "sk-test")
            Issue.record("应当抛错")
        } catch let error as OpenCodeUsageError {
            guard case .http(500) = error else {
                Issue.record("期望 http(500)，实际 \(error)")
                return
            }
        }
    }

    @Test("坏 JSON 归到 invalidResponse")
    func mapsInvalidJSON() async throws {
        MockUsageURLProtocol.respond(status: 200, body: "not-json")

        do {
            _ = try await usageClient().fetch(token: "sk-test")
            Issue.record("应当抛错")
        } catch let error as OpenCodeUsageError {
            #expect(error == .invalidResponse)
        }
    }

    @Test("网络错误归到 transport，并保留原因")
    func mapsTransportError() async throws {
        MockUsageURLProtocol.fail(URLError(.timedOut))

        do {
            _ = try await usageClient().fetch(token: "sk-test")
            Issue.record("应当抛错")
        } catch let error as OpenCodeUsageError {
            guard case .transport(let message) = error else {
                Issue.record("期望 transport，实际 \(error)")
                return
            }
            #expect(!message.isEmpty)
        }
    }

    @Test("百分比裁剪到 0...100")
    func clampsPercent() async throws {
        MockUsageURLProtocol.respond(
            status: 200,
            body: #"{"usage":{"rolling":{"status":"ok","percent":-5,"resetsAt":"2026-09-14T00:00:00Z"},"weekly":{"status":"warning","percent":140,"resetsAt":"2026-09-14T00:00:00Z"},"monthly":{"status":"ok","percent":100,"resetsAt":"2026-09-30T00:00:00Z"}}}"#
        )

        let usage = try await usageClient().fetch(token: "sk-test")

        #expect(usage.rolling?.clampedPercent == 0)
        #expect(usage.rolling?.fraction == 0)
        #expect(usage.weekly?.clampedPercent == 100)
        #expect(usage.weekly?.fraction == 1)
        #expect(usage.monthly?.clampedPercent == 100)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run:

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/OpenCodeUsageTests
```

Expected: compile fails because `OpenCodeUsageClient`, `OpenCodeUsageError` and `ChatKeyStore.savedKey` do not exist.

- [ ] **Step 3: Implement the model and client**

Create `Feral/Core/Runtime/OpenCodeUsage.swift`:

```swift
import Foundation

/// OpenCode Go 订阅额度。接口只给百分比，美元换算不在客户端做。
struct OpenCodeUsage: Decodable, Equatable, Sendable {
    struct Window: Decodable, Equatable, Sendable {
        let status: String
        let percent: Double
        let resetsAt: Date

        var clampedPercent: Double { min(max(percent, 0), 100) }
        var fraction: Double { clampedPercent / 100 }

        private enum CodingKeys: String, CodingKey {
            case status
            case percent
            case resetsAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try container.decodeIfPresent(String.self, forKey: .status) ?? "ok"
            percent = try container.decodeIfPresent(Double.self, forKey: .percent) ?? 0
            let raw = try container.decode(String.self, forKey: .resetsAt)
            guard let date = OpenCodeUsage.date(from: raw) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .resetsAt,
                    in: container,
                    debugDescription: "无法解析 resetsAt：\(raw)"
                )
            }
            resetsAt = date
        }
    }

    let rolling: Window?
    let weekly: Window?
    let monthly: Window?

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func date(from string: String) -> Date? {
        fractionalFormatter.date(from: string) ?? plainFormatter.date(from: string)
    }
}

enum OpenCodeUsageError: LocalizedError, Equatable {
    case notSignedIn
    case unauthorized
    case http(Int)
    case invalidResponse
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "登录或保存 API Key 后可查看用量。"
        case .unauthorized: "OpenCode 凭据无效或已过期，请重新登录。"
        case .http(let status): "读取用量失败（HTTP \(status)）。"
        case .invalidResponse: "OpenCode 返回的用量数据看不懂，请稍后再试。"
        case .transport(let message): "读取用量失败：\(message)"
        }
    }
}

/// 读 OpenCode Go 的订阅用量。凭据优先用 OAuth access token，其次手动 API Key。
struct OpenCodeUsageClient: Sendable {
    static let endpoint = URL(string: "https://opencode.ai/zen/go/v1/usage")!

    var session: URLSession = .shared

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// 界面入口：自己找凭据。
    func fetch() async throws -> OpenCodeUsage {
        let token: String
        if let oauth = try await OpenCodeAuth.shared.validAccessToken() {
            token = oauth
        } else if let key = ChatKeyStore.savedKey(provider: .openCodeGo) {
            token = key
        } else {
            throw OpenCodeUsageError.notSignedIn
        }
        return try await fetch(token: token)
    }

    /// 测试入口：凭据由调用方给，不碰钥匙串。
    func fetch(token: String) async throws -> OpenCodeUsage {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Feral/0.1.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OpenCodeUsageError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OpenCodeUsageError.invalidResponse
        }
        switch http.statusCode {
        case 200:
            break
        case 401, 403:
            throw OpenCodeUsageError.unauthorized
        default:
            throw OpenCodeUsageError.http(http.statusCode)
        }

        guard let payload = try? JSONDecoder().decode(Response.self, from: data) else {
            throw OpenCodeUsageError.invalidResponse
        }
        return payload.usage
    }

    private struct Response: Decodable {
        let usage: OpenCodeUsage
    }
}
```

Modify `Feral/Core/Runtime/ChatKeyStore.swift`，在 `fingerprint` 后加：

```swift
    /// 给用量查询这类只读调用取 Key；界面显示仍用 `fingerprint`。
    static func savedKey(provider: ChatProvider) -> String? {
        try? current(provider: provider)
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run the same focused test command as Step 2.

Expected: all `OpenCodeUsageTests` pass.

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Runtime/OpenCodeUsage.swift \
  Feral/Core/Runtime/ChatKeyStore.swift \
  FeralTests/OpenCodeUsageTests.swift
git commit -m "feat: add OpenCode Go usage client"
```

---

### Task 2: 用量区块与设置页接入

**Files:**
- Modify: `Feral/Core/Support/DateFormat.swift`
- Create: `Feral/Features/Chat/OpenCodeUsageSection.swift`
- Modify: `Feral/Features/Chat/SettingSheet.swift`
- Test: `FeralTests/DateFormatTests.swift`

**Interfaces:**
- Consumes: `OpenCodeUsage`、`OpenCodeUsage.Window`、`OpenCodeUsageClient.fetch()`、`OpenCodeUsageError`（Task 1）。
- Produces: `OpenCodeUsageSection()`（无参数 View）、`DateFormat.shortDateTimeText(_ date: Date) -> String`。

- [ ] **Step 1: Write the failing DateFormat test**

Create `FeralTests/DateFormatTests.swift`:

```swift
import Foundation
import Testing

@testable import Feral

@Suite("日期文案")
struct DateFormatTests {
    @Test("用量重置时间显示为 M/d HH:mm")
    func shortDateTime() throws {
        let date = try #require(
            Calendar.current.date(
                from: DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 29)
            )
        )

        #expect(DateFormat.shortDateTimeText(date) == "9/30 23:29")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/DateFormatTests
```

Expected: compile fails because `shortDateTimeText` does not exist.

- [ ] **Step 3: Implement the date helper and usage section**

In `Feral/Core/Support/DateFormat.swift`，在 `shortText` 后加：

```swift
    /// 「9/30 23:29」
    static func shortDateTimeText(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(
            format: "%d/%d %02d:%02d",
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0
        )
    }
```

Create `Feral/Features/Chat/OpenCodeUsageSection.swift`：

```swift
import SwiftUI

/// OpenCode Go 订阅用量。三档额度都只显示百分比和重置时间。
struct OpenCodeUsageSection: View {
    private let client = OpenCodeUsageClient()

    @State private var state: LoadState = .loading
    @State private var isLoading = false

    private enum LoadState {
        case loading
        case loaded(OpenCodeUsage)
        case unavailable
        case failed(String)
    }

    var body: some View {
        Section {
            content
        } header: {
            HStack {
                Text("用量")
                Spacer()
                if case .loaded = state {
                    Button(isLoading ? "刷新中…" : "刷新") {
                        Task { await load() }
                    }
                    .font(.caption)
                    .disabled(isLoading)
                }
            }
        } footer: {
            Text("OpenCode Go 订阅额度，数据来自服务端。")
        }
        .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                Text("正在读取用量…")
                    .foregroundStyle(.secondary)
            }
        case .unavailable:
            Text(OpenCodeUsageError.notSignedIn.localizedDescription)
                .foregroundStyle(.secondary)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                Button("重试") {
                    Task { await load() }
                }
            }
        case .loaded(let usage):
            ForEach(rows(for: usage)) { row in
                usageRow(title: row.title, window: row.window)
            }
        }
    }

    private struct Row: Identifiable {
        let title: String
        let window: OpenCodeUsage.Window
        var id: String { title }
    }

    private func rows(for usage: OpenCodeUsage) -> [Row] {
        let candidates: [(String, OpenCodeUsage.Window?)] = [
            ("5 小时", usage.rolling),
            ("本周", usage.weekly),
            ("本月", usage.monthly),
        ]
        return candidates.compactMap { title, window in
            window.map { Row(title: title, window: $0) }
        }
    }

    private func usageRow(title: String, window: OpenCodeUsage.Window) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(window.clampedPercent.rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(tint(for: window))
            }
            ProgressView(value: window.fraction)
                .tint(tint(for: window))
            HStack(spacing: 6) {
                Text("\(DateFormat.shortDateTimeText(window.resetsAt)) 重置")
                if window.status != "ok" {
                    Text(window.status)
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func tint(for window: OpenCodeUsage.Window) -> Color {
        if window.status != "ok" { return .orange }
        switch window.clampedPercent {
        case ..<70: return .green
        case ..<90: return .orange
        default: return .red
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            state = .loaded(try await client.fetch())
        } catch OpenCodeUsageError.notSignedIn {
            state = .unavailable
        } catch {
            if case .loaded = state { return }
            state = .failed(error.localizedDescription)
        }
    }
}
```

Modify `Feral/Features/Chat/SettingSheet.swift`，在 `switch pane { ... }` 之后、`AsrKeySection()` 之前加：

```swift
                OpenCodeUsageSection()
```

- [ ] **Step 4: Run tests and build**

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/DateFormatTests
make build
```

Expected: DateFormat test passes；`make build` 输出 `** BUILD SUCCEEDED **`。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Support/DateFormat.swift \
  Feral/Features/Chat/OpenCodeUsageSection.swift \
  Feral/Features/Chat/SettingSheet.swift \
  FeralTests/DateFormatTests.swift
git commit -m "feat: show OpenCode Go usage in settings"
```

---

### Task 3: 全量验证

**Files:**
- No code changes expected.

**Interfaces:**
- Consumes: Task 1、Task 2 的全部产物。

- [ ] **Step 1: Run the full test suite**

```bash
make test
```

Expected: 输出里没有 `error:` 或 `✘`，并出现测试运行汇总。

- [ ] **Step 2: Build the app**

```bash
make build
```

Expected: `** BUILD SUCCEEDED **`。

- [ ] **Step 3: Manual check（有可用凭据时）**

在模拟器或真机打开设置页：

- 已登录 / 已保存 API Key：出现「用量」区，三档百分比和重置时间正常显示；点「刷新」会重新请求。
- 未登录 / 没 Key：显示「登录或保存 API Key 后可查看用量。」，不转圈。
- 断网后点「刷新」：显示可读错误和「重试」，不崩溃。
- 关闭再打开设置、切换「账号登录 / API Key」页签：其他区块行为不变。

- [ ] **Step 4: Commit（仅在手动检查产生改动时）**

```bash
git add -A
git commit -m "test: verify OpenCode Go usage"
```
