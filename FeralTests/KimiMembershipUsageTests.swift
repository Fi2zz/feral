import Foundation
import Testing

@testable import Feral

final class MockKimiMembershipURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) -> (status: Int, body: String))?
    private static var captured: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static func respond(_ handler: @escaping (URLRequest) -> (status: Int, body: String)) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        captured = []
    }

    static func respond(status: Int, body: String) {
        respond { _ in (status, body) }
    }

    static func fail(_ error: any Error) {
        lock.lock()
        defer { lock.unlock() }
        handler = { _ in throw error }
        captured = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.captured.append(request)
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, body) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url ?? KimiMembershipUsageClient.endpoint,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func mockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockKimiMembershipURLProtocol.self]
    return URLSession(configuration: configuration)
}

/// URLProtocol 里 POST body 通常在 httpBodyStream，不在 httpBody。
private func bodyString(_ request: URLRequest) -> String {
    if let data = request.httpBody {
        return String(decoding: data, as: UTF8.self)
    }
    guard let stream = request.httpBodyStream else { return "" }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return String(decoding: data, as: UTF8.self)
}

private let membershipBody = #"""
{
  "ratelimit5h": {"enabled": true, "ratio": 0.42, "resetTime": "2026-12-11T15:00:00.000Z"},
  "ratelimit7d": {"enabled": true, "ratio": "0.86", "resetTime": "2026-12-15T00:00:00Z"},
  "subscriptionBalance": {"amountUsedRatio": 0.5511, "expireTime": "2026-12-25T00:00:00.000Z"}
}
"""#

private let codingBody = #"""
{"usages":{
  "limit_5h":{"used_ratio":0.12,"reset_time":"2026-12-11T15:00:00.000Z"},
  "limit_7d":{"used_ratio":0.34,"reset_time":"2026-12-15T00:00:00Z"}
}}
"""#

@Suite("Kimi 会员用量", .serialized)
struct KimiMembershipUsageTests {
    private func client() -> KimiMembershipUsageClient {
        KimiMembershipUsageClient(session: mockSession(), credential: { _ in "token" })
    }

    @Test("解析 5 小时 / 7 天 / 月度余额")
    func decodesMembershipUsage() async throws {
        MockKimiMembershipURLProtocol.respond(status: 200, body: membershipBody)

        let usage = try await client().fetch(token: "token")

        #expect(usage.fiveHour?.usedFraction == 0.42)
        #expect(usage.weekly?.usedFraction == 0.86)
        #expect(usage.monthly?.usedFraction == 0.5511)
        #expect(usage.monthly?.resetsAt != nil)
    }

    @Test("兼容 snake_case 字段")
    func decodesSnakeCase() async throws {
        MockKimiMembershipURLProtocol.respond(
            status: 200,
            body: #"""
            {"ratelimit_5h":{"enabled":true,"ratio":0.1,"reset_time":"2026-12-11T15:00:00Z"},
             "ratelimit_7d":{"enabled":true,"ratio":0.2,"reset_time":"2026-12-15T00:00:00Z"},
             "subscription_balance":{"amount_used_ratio":0.3,"expire_time":"2026-12-25T00:00:00Z"}}
            """#
        )

        let usage = try await client().fetch(token: "token")

        #expect(usage.fiveHour?.usedFraction == 0.1)
        #expect(usage.weekly?.usedFraction == 0.2)
        #expect(usage.monthly?.usedFraction == 0.3)
    }

    @Test("窗口 disabled 时不显示")
    func disabledWindowIsHidden() async throws {
        MockKimiMembershipURLProtocol.respond(
            status: 200,
            body: #"{"ratelimit5h":{"enabled":false,"ratio":0.9}}"#
        )

        let usage = try await client().fetch(token: "token")

        #expect(usage.fiveHour == nil)
    }

    @Test("请求头、协议版本和 body 正确")
    func requestShape() async throws {
        MockKimiMembershipURLProtocol.respond(status: 200, body: membershipBody)

        _ = try await client().fetch(token: "token")

        let request = try #require(MockKimiMembershipURLProtocol.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://www.kimi.com/apiv2/kimi.gateway.membership.v2.MembershipService/GetSubscriptionStats")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Connect-Protocol-Version") == "1")
        #expect(request.value(forHTTPHeaderField: "x-msh-platform") == "ios")
        #expect(request.value(forHTTPHeaderField: "X-Language") == "zh-CN")
        #expect(request.value(forHTTPHeaderField: "R-Timezone")?.isEmpty == false)
        #expect(bodyString(request).contains("mute_notice"))
    }

    @Test("400 时换 camelCase body 重试")
    func retriesWithCamelCaseBody() async throws {
        MockKimiMembershipURLProtocol.respond { request in
            if MockKimiMembershipURLProtocol.requests.count == 1 {
                return (400, "")
            }
            return (200, membershipBody)
        }

        let usage = try await client().fetch(token: "token")

        #expect(usage.monthly?.usedFraction == 0.5511)
        #expect(MockKimiMembershipURLProtocol.requests.count == 2)
        let second = try #require(MockKimiMembershipURLProtocol.requests.last)
        #expect(bodyString(second).contains("muteNotice"))
    }

    @Test("401/403 映射为 unauthorized")
    func mapsUnauthorized() async throws {
        for status in [401, 403] {
            MockKimiMembershipURLProtocol.respond(status: status, body: "")
            do {
                _ = try await client().fetch(token: "token")
                Issue.record("应当抛错")
            } catch let error as KimiUsageError {
                #expect(error == .unauthorized)
            }
        }
    }

    @Test("404 映射为 unsupported")
    func mapsUnsupported() async throws {
        MockKimiMembershipURLProtocol.respond(status: 404, body: "")

        do {
            _ = try await client().fetch(token: "token")
            Issue.record("应当抛错")
        } catch let error as KimiUsageError {
            #expect(error == .unsupported)
        }
    }

    @Test("其它状态码映射为 http")
    func mapsHTTPStatus() async throws {
        MockKimiMembershipURLProtocol.respond(status: 500, body: "")

        do {
            _ = try await client().fetch(token: "token")
            Issue.record("应当抛错")
        } catch let error as KimiUsageError {
            #expect(error == .http(500))
        }
    }

    @Test("坏 JSON 映射为 invalidResponse")
    func mapsInvalidJSON() async throws {
        MockKimiMembershipURLProtocol.respond(status: 200, body: "not-json")

        do {
            _ = try await client().fetch(token: "token")
            Issue.record("应当抛错")
        } catch let error as KimiUsageError {
            #expect(error == .invalidResponse)
        }
    }

    @Test("网络错误映射为 transport")
    func mapsTransport() async throws {
        MockKimiMembershipURLProtocol.fail(URLError(.timedOut))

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

    @Test("会员接口优先，包含本月")
    func sourcePrefersMembership() async throws {
        MockKimiMembershipURLProtocol.respond { request in
            request.url?.host == "www.kimi.com" ? (200, membershipBody) : (200, codingBody)
        }
        let source = KimiSubscriptionSource(
            membershipClient: KimiMembershipUsageClient(session: mockSession(), credential: { _ in "token" }),
            client: KimiUsageClient(session: mockSession(), credential: { _ in "token" })
        )

        let availability = try await source.loadSubscriptionUsage()

        guard case .available(let snapshot) = availability else {
            Issue.record("应当有额度")
            return
        }
        #expect(snapshot.windows.map(\.title) == ["5 小时", "本周", "本月"])
        #expect(snapshot.windows[2].usedFraction == 0.5511)
    }

    @Test("会员接口失败时回退到 coding 接口")
    func sourceFallsBackToCoding() async throws {
        MockKimiMembershipURLProtocol.respond { request in
            request.url?.host == "www.kimi.com" ? (404, "") : (200, codingBody)
        }
        let source = KimiSubscriptionSource(
            membershipClient: KimiMembershipUsageClient(session: mockSession(), credential: { _ in "token" }),
            client: KimiUsageClient(session: mockSession(), credential: { _ in "token" })
        )

        let availability = try await source.loadSubscriptionUsage()

        guard case .available(let snapshot) = availability else {
            Issue.record("应当有额度")
            return
        }
        #expect(snapshot.windows.map(\.title) == ["5 小时", "本周"])
        #expect(snapshot.windows[0].usedFraction == 0.12)
    }
}
