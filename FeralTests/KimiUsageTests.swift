import Foundation
import Testing

@testable import Feral

/// 按顺序返回响应，并记录每次请求；用于覆盖 401 后重试。
final class MockKimiUsageURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var responses: [(status: Int, body: String)] = []
    private static var captured: [URLRequest] = []
    private static var failure: (any Error)?

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static func respond(sequence: [(status: Int, body: String)]) {
        lock.lock()
        defer { lock.unlock() }
        responses = sequence
        captured = []
        failure = nil
    }

    static func fail(_ error: any Error) {
        lock.lock()
        defer { lock.unlock() }
        responses = []
        captured = []
        failure = error
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let failure = Self.failure
        let next = Self.responses.isEmpty ? nil : Self.responses.removeFirst()
        Self.captured.append(request)
        Self.lock.unlock()

        if let failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        guard let next else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let response = HTTPURLResponse(
            url: request.url ?? KimiUsageClient.endpoint,
            statusCode: next.status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(next.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class CredentialRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []

    var calls: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    func record(_ forceRefresh: Bool) {
        lock.lock()
        values.append(forceRefresh)
        lock.unlock()
    }
}

private func mockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockKimiUsageURLProtocol.self]
    return URLSession(configuration: configuration)
}

private let newShapeBody = #"""
{"usages":{
  "limit_5h":{"used_ratio":0.42,"reset_time":"2026-12-11T15:00:00.000Z"},
  "limit_7d":{"used_ratio":"0.86","reset_time":"2026-12-15T00:00:00Z"},
  "limit_month_total":{"used_ratio":0.31,"reset_time":"2027-01-01T00:00:00Z"}
}}
"""#

private let legacyBody = #"""
{"usage":{"limit":"100","remaining":"75","resetTime":"2026-12-15T00:00:00Z"},
 "limits":[{
   "window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},
   "detail":{"limit":"100","used":"40","resetTime":"2026-12-11T15:00:00Z"}
 }]}
"""#

@Suite("Kimi 用量", .serialized)
struct KimiUsageTests {
    private func client() -> KimiUsageClient {
        KimiUsageClient(session: mockSession(), credential: { _ in "token" })
    }

    @Test("新版 usages 解码")
    func decodesNewShape() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(200, newShapeBody)])

        let usage = try await client().fetch(token: "token")

        #expect(usage.fiveHour?.usedFraction == 0.42)
        #expect(usage.weekly?.usedFraction == 0.86)
        #expect(usage.monthTotal?.usedFraction == 0.31)
        #expect(usage.fiveHour?.resetsAt != nil)
        #expect(usage.weekly?.resetsAt != nil)
    }

    @Test("旧版 usage 和 limits 解码")
    func decodesLegacyShape() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(200, legacyBody)])

        let usage = try await client().fetch(token: "token")

        #expect(usage.fiveHour?.usedFraction == 0.4)
        #expect(usage.weekly?.usedFraction == 0.25)
        #expect(usage.monthTotal == nil)
    }

    @Test("新版优先，旧版补缺")
    func prefersNewAndFillsLegacy() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(
            200,
            #"{"usages":{"limit_5h":{"used_ratio":0.1}},"usage":{"limit":100,"used":25}}"#
        )])

        let usage = try await client().fetch(token: "token")

        #expect(usage.fiveHour?.usedFraction == 0.1)
        #expect(usage.weekly?.usedFraction == 0.25)
    }

    @Test("坏窗口只丢自己")
    func badWindowDoesNotDropOthers() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(
            200,
            #"{"usages":{"limit_5h":{"reset_time":"2026-12-11T15:00:00Z"},"limit_7d":{"used_ratio":0.5}}}"#
        )])

        let usage = try await client().fetch(token: "token")

        #expect(usage.fiveHour == nil)
        #expect(usage.weekly?.usedFraction == 0.5)
    }

    @Test("比例裁剪到 0...1")
    func clampsFraction() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(
            200,
            #"{"usages":{"limit_5h":{"used_ratio":1.4},"limit_7d":{"used_ratio":-0.2}}}"#
        )])

        let usage = try await client().fetch(token: "token")

        #expect(usage.fiveHour?.clampedFraction == 1)
        #expect(usage.weekly?.clampedFraction == 0)
    }

    @Test("请求头和 URL 正确")
    func requestShape() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(200, newShapeBody)])

        _ = try await client().fetch(token: "token")

        let request = try #require(MockKimiUsageURLProtocol.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.kimi.com/coding/v1/usages")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Feral/0.1.0")
    }

    @Test("401 后强制刷新一次并重试")
    func retriesOnceAfter401() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(401, ""), (200, newShapeBody)])
        let recorder = CredentialRecorder()
        let client = KimiUsageClient(session: mockSession()) { forceRefresh in
            recorder.record(forceRefresh)
            return forceRefresh ? "fresh" : "stale"
        }

        let usage = try await client.fetch()

        #expect(usage.fiveHour?.usedFraction == 0.42)
        #expect(recorder.calls == [false, true])
        #expect(MockKimiUsageURLProtocol.requests.map {
            $0.value(forHTTPHeaderField: "Authorization")
        } == ["Bearer stale", "Bearer fresh"])
    }

    @Test("未登录映射为 notLoggedIn")
    func mapsNotLoggedIn() async {
        let client = KimiUsageClient(session: mockSession()) { _ in
            throw KimiAuthError.notLoggedIn
        }

        do {
            _ = try await client.fetch()
            Issue.record("应当抛错")
        } catch let error as KimiUsageError {
            #expect(error == .notLoggedIn)
        } catch {
            Issue.record("期望 KimiUsageError，实际 \(error)")
        }
    }

    @Test("401/403 映射为 unauthorized")
    func mapsUnauthorized() async throws {
        for status in [401, 403] {
            MockKimiUsageURLProtocol.respond(sequence: [(status, "")])

            do {
                _ = try await client().fetch(token: "token")
                Issue.record("应当抛错")
            } catch let error as KimiUsageError {
                #expect(error == .unauthorized)
            }
        }
    }

    @Test("额度冻结映射为 frozen")
    func mapsFrozen() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(
            403,
            #"{"error":{"message":"access terminated","type":"access_terminated_error"}}"#
        )])

        do {
            _ = try await client().fetch(token: "token")
            Issue.record("应当抛错")
        } catch let error as KimiUsageError {
            #expect(error == .frozen)
        }
    }

    @Test("404 映射为 unsupported")
    func mapsUnsupported() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(404, "")])

        do {
            _ = try await client().fetch(token: "token")
            Issue.record("应当抛错")
        } catch let error as KimiUsageError {
            #expect(error == .unsupported)
        }
    }

    @Test("其它状态码带上 HTTP 状态")
    func mapsHTTPStatus() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(500, "")])

        do {
            _ = try await client().fetch(token: "token")
            Issue.record("应当抛错")
        } catch let error as KimiUsageError {
            #expect(error == .http(500))
        }
    }

    @Test("坏 JSON 映射为 invalidResponse")
    func mapsInvalidJSON() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(200, "not-json")])

        do {
            _ = try await client().fetch(token: "token")
            Issue.record("应当抛错")
        } catch let error as KimiUsageError {
            #expect(error == .invalidResponse)
        }
    }

    @Test("网络错误映射为 transport")
    func mapsTransport() async throws {
        MockKimiUsageURLProtocol.fail(URLError(.timedOut))

        do {
            _ = try await client().fetch(token: "token")
            Issue.record("应当抛错")
        } catch let error as KimiUsageError {
            guard case .transport(let message) = error else {
                Issue.record("期望 transport，实际 \(error)")
                return
            }
            #expect(!message.isEmpty)
        }
    }

    @Test("Kimi 订阅额度映射成通用窗口")
    func kimiSourceMapsWindows() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(200, newShapeBody)])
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
}
