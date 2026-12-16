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

private let modelUsageBody = #"""
{"items":[
  {"provider":"opencode-go","model":"glm-5.3","totalRequests":"10","totalInputTokens":"1000","totalOutputTokens":"200","totalCacheReadTokens":"300","totalCacheWrite5mTokens":"70","totalCacheWrite1hTokens":"30","totalCostMicroCents":"50000000"},
  {"provider":"opencode","model":"gpt-5.6-luna","totalRequests":"5","totalInputTokens":"100","totalOutputTokens":"50","totalCostMicroCents":"99999999"},
  {"provider":"opencode-go","model":"deepseek-v4.1-flash","totalRequests":2,"totalInputTokens":2000,"totalOutputTokens":300,"totalCacheReadTokens":0,"totalCacheWrite5mTokens":0,"totalCacheWrite1hTokens":0,"totalCostMicroCents":100000000}
]}
"""#

private struct UsagePayload: Decodable {
    let usage: OpenCodeUsage
}

private func decodeUsage(_ body: String = fullUsageBody) throws -> OpenCodeUsage {
    try JSONDecoder().decode(UsagePayload.self, from: Data(body.utf8)).usage
}

private func usageDate(_ raw: String) -> Date {
    OpenCodeUsage.date(from: raw)!
}

private func queryItems(from url: URL?) -> [String: String] {
    guard let url,
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return [:]
    }
    return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map {
        ($0.name, $0.value ?? "")
    })
}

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

    @Test("模型用量过滤非 Go 模型，按花费降序，兼容字符串数字")
    func decodesModelUsage() async throws {
        MockUsageURLProtocol.respond(status: 200, body: modelUsageBody)

        let models = try await usageClient().fetchModels(token: "sk-test")

        #expect(models.count == 2)
        #expect(models[0].model == "deepseek-v4.1-flash")
        #expect(models[0].costMicroCents == 100_000_000)
        #expect(models[0].costUSD == 1)
        #expect(models[0].tokens == 2_300)
        #expect(models[0].requests == 2)
        #expect(models[1].model == "glm-5.3")
        #expect(models[1].costMicroCents == 50_000_000)
        #expect(models[1].cacheWrite5mTokens == 70)
        #expect(models[1].cacheWrite1hTokens == 30)
        #expect(models[1].cacheWriteTokens == 100)
        #expect(models[1].tokens == 1_600)
        #expect(models[1].requests == 10)
    }

    @Test("模型用量请求带 30 天范围和分页")
    func sendsModelUsageRequest() async throws {
        MockUsageURLProtocol.respond(status: 200, body: modelUsageBody)

        _ = try await usageClient().fetchModels(token: "sk-test")

        let request = try #require(MockUsageURLProtocol.lastRequest)
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(request.httpMethod == "GET")
        #expect(url.path == "/console/api/usage/models")
        #expect(components.queryItems?.first { $0.name == "range" }?.value == "30d")
        #expect(components.queryItems?.first { $0.name == "pageSize" }?.value == "100")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Feral/0.1.0")
    }

    @Test("模型用量按今天、日期区间、全部生成查询参数")
    func sendsModelUsageQueries() async throws {
        MockUsageURLProtocol.respond(status: 200, body: #"{"items":[]}"#)
        let client = usageClient()
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let weekLater = calendar.date(byAdding: .day, value: 6, to: day)!

        _ = try await client.fetchModels(token: "sk-test", query: .init(since: day))
        var items = queryItems(from: MockUsageURLProtocol.lastRequest?.url)
        #expect(items["since"]?.hasSuffix("Z") == true)
        #expect(items["from"] == nil)
        #expect(items["to"] == nil)
        #expect(items["range"] == nil)

        _ = try await client.fetchModels(token: "sk-test", query: .init(from: day, to: weekLater))
        items = queryItems(from: MockUsageURLProtocol.lastRequest?.url)
        #expect(items["since"] == nil)
        #expect(items["from"] != nil)
        #expect(items["to"] != nil)
        #expect(items["range"] == nil)

        _ = try await client.fetchModels(token: "sk-test", query: .init(all: true))
        items = queryItems(from: MockUsageURLProtocol.lastRequest?.url)
        #expect(items["range"] == "all")
        #expect(items["from"] == nil)
        #expect(items["to"] == nil)
    }

    @Test("模型用量空列表不报错")
    func decodesEmptyModelUsage() async throws {
        MockUsageURLProtocol.respond(status: 200, body: #"{"items":[]}"#)

        let models = try await usageClient().fetchModels(token: "sk-test")

        #expect(models.isEmpty)
    }

    @Test("模型用量刷新失败保留旧列表")
    func modelRefreshFailureKeepsRows() async throws {
        MockUsageURLProtocol.respond(status: 200, body: modelUsageBody)
        let models = try await usageClient().fetchModels(token: "sk-test")
        var state = OpenCodeModelUsageLoadState()
        state.succeed(models)

        state.fail("网络断了")

        #expect(state.phase == .loaded(models))
        #expect(state.refreshError == "网络断了")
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

    @Test("单个窗口 resetsAt 坏掉只影响这一行的重置时间")
    func badResetDoesNotDropWholeResponse() async throws {
        MockUsageURLProtocol.respond(
            status: 200,
            body: #"{"usage":{"rolling":{"status":"ok","percent":5,"resetsAt":"2026-09-10T22:28:25.778Z"},"weekly":{"status":"ok","percent":2,"resetsAt":"not-a-date"},"monthly":{"status":"ok","percent":7,"resetsAt":"2026-09-30T23:29:32.778Z"}}}"#
        )

        let usage = try await usageClient().fetch(token: "sk-test")

        #expect(usage.rolling != nil)
        #expect(usage.weekly != nil)
        #expect(usage.weekly?.resetsAt == nil)
        #expect(usage.monthly != nil)
    }

    @Test("单个窗口缺 percent 只丢这一档，不编造 0%")
    func missingPercentDropsOnlyThatWindow() async throws {
        MockUsageURLProtocol.respond(
            status: 200,
            body: #"{"usage":{"rolling":{"status":"ok","percent":5,"resetsAt":"2026-09-10T22:28:25.778Z"},"weekly":{"status":"ok","resetsAt":"2026-09-14T00:00:00Z"},"monthly":{"status":"ok","percent":7,"resetsAt":"2026-09-30T23:29:32.778Z"}}}"#
        )

        let usage = try await usageClient().fetch(token: "sk-test")

        #expect(usage.rolling != nil)
        #expect(usage.weekly == nil)
        #expect(usage.monthly != nil)
    }

    @Test("resetsAt 缺失仍保留窗口，只隐藏重置时间")
    func missingResetKeepsWindow() async throws {
        MockUsageURLProtocol.respond(
            status: 200,
            body: #"{"usage":{"rolling":{"status":"ok","percent":5,"resetsAt":"2026-09-10T22:28:25.778Z"},"weekly":{"status":"ok","percent":2},"monthly":{"status":"ok","percent":7,"resetsAt":"2026-09-30T23:29:32.778Z"}}}"#
        )

        let usage = try await usageClient().fetch(token: "sk-test")

        #expect(usage.weekly?.percent == 2)
        #expect(usage.weekly?.resetsAt == nil)
    }

    @Test("凭据解析：OAuth 优先，其次保存的 Key")
    func resolvesCredentialOrder() async throws {
        let oauth = try await OpenCodeUsageClient.resolveCredential(
            oauth: { "oauth-token" },
            savedKey: { "saved-key" }
        )
        #expect(oauth == "oauth-token")

        let saved = try await OpenCodeUsageClient.resolveCredential(
            oauth: { nil },
            savedKey: { "saved-key" }
        )
        #expect(saved == "saved-key")

        let none = try await OpenCodeUsageClient.resolveCredential(
            oauth: { nil },
            savedKey: { nil }
        )
        #expect(none == nil)
    }

    @Test("凭据解析：空串视为没有")
    func emptyCredentialIsMissing() async throws {
        let token = try await OpenCodeUsageClient.resolveCredential(
            oauth: { "" },
            savedKey: { "" }
        )
        #expect(token == nil)
    }

    @Test("fetch() 没凭据抛 notSignedIn")
    func fetchWithoutCredential() async {
        let client = OpenCodeUsageClient(
            session: mockUsageSession(),
            credential: { nil }
        )

        do {
            _ = try await client.fetch()
            Issue.record("应当抛错")
        } catch let error as OpenCodeUsageError {
            #expect(error == .notSignedIn)
        } catch {
            Issue.record("期望 notSignedIn，实际 \(error)")
        }
    }

    @Test("fetch() 使用注入的凭据发请求")
    func fetchUsesInjectedCredential() async throws {
        MockUsageURLProtocol.respond(status: 200, body: fullUsageBody)
        let client = OpenCodeUsageClient(
            session: mockUsageSession(),
            credential: { "injected-token" }
        )

        _ = try await client.fetch()

        let request = try #require(MockUsageURLProtocol.lastRequest)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer injected-token")
    }

    @Test("刷新失败保留旧用量并记录错误")
    func refreshFailureKeepsRows() throws {
        let usage = try decodeUsage()
        var state = OpenCodeUsageLoadState()
        state.succeed(usage)

        state.fail("网络断了")

        #expect(state.phase == .loaded(usage))
        #expect(state.refreshError == "网络断了")
    }

    @Test("刷新成功清掉旧错误")
    func refreshSuccessClearsError() throws {
        let usage = try decodeUsage()
        var state = OpenCodeUsageLoadState()
        state.succeed(usage)
        state.fail("网络断了")

        state.succeed(usage)

        #expect(state.phase == .loaded(usage))
        #expect(state.refreshError == nil)
    }

    @Test("首次加载失败显示错误")
    func initialFailureShowsError() {
        var state = OpenCodeUsageLoadState()

        state.fail("网络断了")

        #expect(state.phase == .failed("网络断了"))
        #expect(state.refreshError == nil)
    }

    @Test("未登录清掉旧用量")
    func unavailableClearsUsage() throws {
        let usage = try decodeUsage()
        var state = OpenCodeUsageLoadState()
        state.succeed(usage)

        state.markUnavailable()

        #expect(state.phase == .unavailable)
        #expect(state.refreshError == nil)
    }

    @Test("重置回到加载中并清掉错误")
    func resetReturnsToLoading() throws {
        let usage = try decodeUsage()
        var state = OpenCodeUsageLoadState()
        state.succeed(usage)
        state.fail("网络断了")

        state.reset()

        #expect(state.phase == .loading)
        #expect(state.refreshError == nil)
    }

    @Test("OpenCode 订阅额度映射成通用窗口")
    func subscriptionSourceMapsWindows() async throws {
        MockUsageURLProtocol.respond(status: 200, body: fullUsageBody)
        let source = OpenCodeSubscriptionSource(
            client: OpenCodeUsageClient(
                session: mockUsageSession(),
                credential: { "sk-test" }
            ),
            now: { usageDate("2026-10-16T00:00:00Z") }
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

    @Test("周期过半时 16% 预计期末 32%")
    func monthlyForecastProjectsMidCycle() {
        let resetsAt = usageDate("2026-05-01T00:00:00Z")
        let now = usageDate("2026-04-16T00:00:00Z")

        let forecast = OpenCodeUsage.monthlyForecast(percent: 16, resetsAt: resetsAt, now: now)

        #expect(forecast?.percent == 32)
        #expect(abs((forecast?.fraction ?? 0) - 0.32) < 0.0001)
        #expect(forecast?.resetsAt == resetsAt)
    }

    @Test("零用量预计期末为零")
    func monthlyForecastProjectsZeroUsage() {
        let forecast = OpenCodeUsage.monthlyForecast(
            percent: 0,
            resetsAt: usageDate("2026-05-01T00:00:00Z"),
            now: usageDate("2026-04-16T00:00:00Z")
        )

        #expect(forecast?.percent == 0)
        #expect(forecast?.fraction == 0)
    }

    @Test("预计超过 100% 时保留实际值，进度比例裁剪到 1")
    func monthlyForecastKeepsOverrunPercent() {
        let forecast = OpenCodeUsage.monthlyForecast(
            percent: 70,
            resetsAt: usageDate("2026-05-01T00:00:00Z"),
            now: usageDate("2026-04-16T00:00:00Z")
        )

        #expect(forecast?.percent == 140)
        #expect(forecast?.fraction == 1)
    }

    @Test("缺重置时间、已过期或未开始时不出预测")
    func monthlyForecastRequiresActiveWindow() {
        let reset = usageDate("2026-05-01T00:00:00Z")

        #expect(OpenCodeUsage.monthlyForecast(percent: 16, resetsAt: nil, now: usageDate("2026-04-16T00:00:00Z")) == nil)
        #expect(OpenCodeUsage.monthlyForecast(percent: 16, resetsAt: reset, now: reset) == nil)
        #expect(OpenCodeUsage.monthlyForecast(percent: 16, resetsAt: reset, now: usageDate("2026-03-31T00:00:00Z")) == nil)
    }

    @Test("周期开始不足 1 天不出预测")
    func monthlyForecastWaitsOneDay() {
        let reset = usageDate("2026-05-01T00:00:00Z")

        #expect(OpenCodeUsage.monthlyForecast(percent: 1, resetsAt: reset, now: usageDate("2026-04-01T23:59:59Z")) == nil)
        #expect(OpenCodeUsage.monthlyForecast(percent: 1, resetsAt: reset, now: usageDate("2026-04-02T00:00:00Z"))?.percent == 30)
    }

    @Test("月度起点按 UTC 自然月回退并收敛月末")
    func monthlyForecastClampsMonthEnd() {
        let forecast2026 = OpenCodeUsage.monthlyForecast(
            percent: 16,
            resetsAt: usageDate("2026-03-31T00:00:00Z"),
            now: usageDate("2026-03-15T12:00:00Z")
        )
        #expect(forecast2026?.percent == 32)

        let forecast2024 = OpenCodeUsage.monthlyForecast(
            percent: 16,
            resetsAt: usageDate("2024-03-31T00:00:00Z"),
            now: usageDate("2024-03-15T12:00:00Z")
        )
        #expect(forecast2024?.percent == 32)
    }

    @Test("没有 monthly 时不出预测")
    func monthlyForecastRequiresMonthlyWindow() throws {
        let usage = try decodeUsage(#"{"usage":{"rolling":{"status":"ok","percent":1}}}"#)

        #expect(usage.monthlyForecast(at: usageDate("2026-04-16T00:00:00Z")) == nil)
    }

    @Test("通用窗口支持超过 100 的显示百分比，默认仍由比例推导")
    func subscriptionWindowSupportsDisplayPercentOverride() {
        let normal = SubscriptionUsageWindow(id: "normal", title: "本月", usedFraction: 0.07)
        #expect(normal.percent == 7)

        let forecast = SubscriptionUsageWindow(
            id: "monthly-forecast",
            title: "预计期末",
            usedFraction: 1,
            resetsAt: nil,
            displayPercent: 140
        )
        #expect(forecast.percent == 140)
        #expect(forecast.usedFraction == 1)
    }

    @Test("OpenCode 订阅额度在月度后映射预计期末行")
    func subscriptionSourceMapsForecastWindow() async throws {
        let body = #"{"usage":{"rolling":{"status":"ok","percent":5,"resetsAt":"2026-04-10T00:00:00Z"},"weekly":{"status":"ok","percent":2,"resetsAt":"2026-04-13T00:00:00Z"},"monthly":{"status":"ok","percent":16,"resetsAt":"2026-05-01T00:00:00Z"}}}"#
        MockUsageURLProtocol.respond(status: 200, body: body)
        let source = OpenCodeSubscriptionSource(
            client: OpenCodeUsageClient(
                session: mockUsageSession(),
                credential: { "sk-test" }
            ),
            now: { usageDate("2026-04-16T00:00:00Z") }
        )

        let availability = try await source.loadSubscriptionUsage()

        guard case .available(let snapshot) = availability else {
            Issue.record("应当有额度")
            return
        }
        #expect(snapshot.windows.map(\.title) == ["5 小时", "本周", "本月", "预计期末"])
        let forecast = try #require(snapshot.windows.last)
        #expect(forecast.id == "monthly-forecast")
        #expect(forecast.percent == 32)
        #expect(abs(forecast.usedFraction - 0.32) < 0.0001)
        #expect(forecast.resetsAt == usageDate("2026-05-01T00:00:00Z"))
        #expect(forecast.status == nil)
    }

    @Test("月度缺重置时间时不追加预计期末行")
    func subscriptionSourceOmitsForecastWithoutReset() async throws {
        MockUsageURLProtocol.respond(
            status: 200,
            body: #"{"usage":{"rolling":{"status":"ok","percent":5,"resetsAt":"2026-04-10T00:00:00Z"},"monthly":{"status":"ok","percent":16}}}"#
        )
        let source = OpenCodeSubscriptionSource(
            client: OpenCodeUsageClient(
                session: mockUsageSession(),
                credential: { "sk-test" }
            ),
            now: { usageDate("2026-04-16T00:00:00Z") }
        )

        let availability = try await source.loadSubscriptionUsage()

        guard case .available(let snapshot) = availability else {
            Issue.record("应当有额度")
            return
        }
        #expect(snapshot.windows.map(\.id) == ["rolling", "monthly"])
    }
}
