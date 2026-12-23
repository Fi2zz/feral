import Foundation
import KimiKit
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
  "limit_month_total":{"used_ratio":0.31,"reset_time":"2027-01-01T00:00:00Z"},
  "limit_month_code":{"used_ratio":0.22,"reset_time":"2027-01-01T00:00:00Z"}
}}
"""#

/// 纯解码/直连协议矩阵（snake_case、legacy 补窗、坏窗隔离、clamp、错误码映射、嵌套 boosterWallet 等）
/// 已由包内 `UsageServiceTests` 25 个用例覆盖；本套件专注 Feral 薄桥接 `KimiUsageClient`/`KimiCodeUsage` 与 `KimiSubscriptionSource`。
@Suite("Kimi 用量桥接与订阅源", .serialized)
struct KimiUsageTests {
    private func client(
        credential: @escaping KimiUsageClient.CredentialProvider = { _ in "token" },
        region: KimiRegion? = .mainland
    ) -> KimiUsageClient {
        KimiUsageClient(session: mockSession(), credential: credential, region: region)
    }

    @Test("桥接 KimiUsageService 直连快照并映射四窗口")
    func mapsSnapshotWindows() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(200, newShapeBody)])
        let usage = try await client().fetch()

        #expect(usage.fiveHour?.usedFraction == 0.42)
        #expect(usage.weekly?.usedFraction == 0.86)
        #expect(usage.monthTotal?.usedFraction == 0.31)
        #expect(usage.monthCode?.usedFraction == 0.22)
        #expect(usage.fiveHour?.resetsAt != nil)
        #expect(usage.fiveHour?.clampedFraction == 0.42)
    }

    @Test("请求 URL 与请求头正确，global 区使用 api.kimi.ai")
    func requestShapeAndRegion() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(200, newShapeBody)])
        _ = try await client(region: .mainland).fetch()
        let mainlandReq = try #require(MockKimiUsageURLProtocol.requests.first)
        #expect(mainlandReq.httpMethod == "GET")
        #expect(mainlandReq.url?.absoluteString == "https://api.kimi.com/coding/v1/usages")
        #expect(mainlandReq.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(mainlandReq.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(mainlandReq.value(forHTTPHeaderField: "User-Agent") == "Feral/0.1.0")

        MockKimiUsageURLProtocol.respond(sequence: [(200, newShapeBody)])
        _ = try await client(region: .global).fetch()
        #expect(MockKimiUsageURLProtocol.requests.first?.url?.absoluteString
                == "https://api.kimi.ai/coding/v1/usages")
    }

    @Test("401 后强制刷新一次重试，持续 401 映射 unauthorized")
    func retriesOnceAfter401() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(401, ""), (200, newShapeBody)])
        let recorder = CredentialRecorder()
        let retrying = client { forceRefresh in
            recorder.record(forceRefresh)
            return forceRefresh ? "fresh" : "stale"
        }
        let usage = try await retrying.fetch()
        #expect(usage.fiveHour?.usedFraction == 0.42)
        #expect(recorder.calls == [false, true])
        #expect(MockKimiUsageURLProtocol.requests.map {
            $0.value(forHTTPHeaderField: "Authorization")
        } == ["Bearer stale", "Bearer fresh"])

        MockKimiUsageURLProtocol.respond(sequence: [(401, ""), (401, "")])
        do {
            _ = try await client { _ in "still-bad" }.fetch()
            Issue.record("持续 401 应抛 unauthorized")
        } catch let error as KimiUsageError {
            #expect(error == .unauthorized)
        }
    }

    @Test("未登录映射 notLoggedIn 且不发 HTTP")
    func mapsNotLoggedIn() async {
        MockKimiUsageURLProtocol.respond(sequence: [])
        let c = client { _ in throw KimiAuthError.notLoggedIn }
        do {
            _ = try await c.fetch()
            Issue.record("未登录不应成功")
        } catch let error as KimiUsageError {
            #expect(error == .notLoggedIn)
        } catch {
            Issue.record("期望 KimiUsageError，实际 \(error)")
        }
        #expect(MockKimiUsageURLProtocol.requests.isEmpty)
    }

    @Test("frozen 与 500 状态映射")
    func mapsFrozenAndHTTP() async {
        MockKimiUsageURLProtocol.respond(sequence: [(
            403,
            #"{"error":{"message":"access terminated","type":"access_terminated_error"}}"#
        )])
        do {
            _ = try await client().fetch()
            Issue.record("冻结应抛错")
        } catch let error as KimiUsageError {
            #expect(error == .frozen)
        } catch {
            Issue.record("错误类型不对：\(error)")
        }

        MockKimiUsageURLProtocol.respond(sequence: [(500, "")])
        do {
            _ = try await client().fetch()
            Issue.record("500 应抛错")
        } catch let error as KimiUsageError {
            #expect(error == .http(500))
        } catch {
            Issue.record("错误类型不对：\(error)")
        }
    }

    @Test("Kimi 订阅额度映射成通用窗口")
    func kimiSourceMapsWindows() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [(200, newShapeBody)])
        let source = KimiSubscriptionSource(
            client: KimiUsageClient(session: mockSession(), credential: { _ in "token" })
        )

        let availability = try await source.loadSubscriptionUsage()

        guard case .available(let snapshot) = availability else {
            Issue.record("应当有额度")
            return
        }
        #expect(snapshot.windows.map(\.title) == ["5 小时", "本周", "本月", "月度 Code 额度"])
        #expect(snapshot.windows[0].usedFraction == 0.42)
    }

    @Test("Kimi 未登录映射为 unavailable")
    func kimiSourceUnavailable() async throws {
        MockKimiUsageURLProtocol.respond(sequence: [])
        let source = KimiSubscriptionSource(
            client: KimiUsageClient(
                session: mockSession(),
                credential: { _ in throw KimiAuthError.notLoggedIn }
            )
        )

        #expect(try await source.loadSubscriptionUsage() == .unavailable)
        #expect(MockKimiUsageURLProtocol.requests.isEmpty)
    }

    @Test("KimiUsageClient 取消统一抛 CancellationError，不转成 transport")
    func cancellationNormalized() async {
        MockKimiUsageURLProtocol.respond(sequence: [])
        do {
            _ = try await client { _ in throw KimiAuthError.cancelled }.fetch()
            Issue.record("KimiAuthError.cancelled 应抛 CancellationError")
        } catch {
            #expect(error is CancellationError)
        }

        MockKimiUsageURLProtocol.fail(URLError(.cancelled))
        do {
            _ = try await client().fetch(token: "token")
            Issue.record("URLError.cancelled 应抛 CancellationError")
        } catch {
            #expect(error is CancellationError)
        }
    }

    @Test("空用量 windows 映射 unsupported")
    func emptyWindowsMapsUnsupported() async {
        MockKimiUsageURLProtocol.respond(sequence: [(200, #"{"usages":{}}"#)])
        let source = KimiSubscriptionSource(
            client: KimiUsageClient(session: mockSession(), credential: { _ in "token" })
        )
        do {
            _ = try await source.loadSubscriptionUsage()
            Issue.record("空窗口应抛 unsupported")
        } catch let error as KimiUsageError {
            #expect(error == .unsupported)
        } catch {
            Issue.record("期望 KimiUsageError，实际 \(error)")
        }
    }
}
