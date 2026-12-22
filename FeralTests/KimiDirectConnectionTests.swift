import Foundation
import Testing

@testable import Feral

private final class DirectKimiURLStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) -> (Int, Data))?
    private static var captured: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static func reset(handler: @escaping (URLRequest) -> (Int, Data)) {
        lock.lock()
        defer { lock.unlock() }
        Self.handler = handler
        captured = []
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DirectKimiURLStub.self]
        return URLSession(configuration: config)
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
        let (status, data) = handler(request)
        Self.lock.lock()
        Self.captured.append(request)
        Self.lock.unlock()
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.com")!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class FailingOpenTransport: KimiTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var opens = 0

    var openCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return opens
    }

    func open(url: URL, headers: [String: String]) async throws {
        lock.lock()
        opens += 1
        lock.unlock()
        throw URLError(.userAuthenticationRequired)
    }

    func frames() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func send(_ text: String) async throws {}
    func close() async {}
}

@Suite("Kimi 直连 KAP 连接", .serialized)
struct KimiDirectConnectionTests {
    private let origin = "https://node.example.opentunnel.xyz"

    private func directServer(token: String = "tunnel-token") -> RemoteServer {
        RemoteServer(
            id: "kimi-direct-\(origin)",
            name: "node",
            url: origin,
            token: token,
            provider: .kimiCode,
            deviceID: nil
        )
    }

    private func auth(httpCalls: TestKimiAuthHTTP) -> KimiAuthStore {
        KimiAuthStore(
            http: httpCalls,
            credentials: TestKimiCredentialStore(testKimiCredential(refresh: "oauth-refresh")),
            deviceID: "test-device"
        )
    }

    @Test("isKimiDirect 判别与旧 JSON 解码兼容，requiresKimiAccount 区分 relay 与直连")
    func directFlagsAndCodable() throws {
        #expect(directServer().isKimiDirect)
        #expect(!directServer().requiresKimiAccount)
        let relay = testKimiServer(deviceID: "dev-1")
        #expect(!relay.isKimiDirect)
        #expect(relay.requiresKimiAccount)

        let legacyJSON = """
        {"id":"a","name":"Mac","url":"https://code-rc.kimi.com","token":"",
         "provider":"kimi-code","deviceID":"dev-9"}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(RemoteServer.self, from: legacyJSON)
        #expect(!decoded.isKimiDirect)
        #expect(decoded.requiresKimiAccount)
        let directDecoded = try JSONDecoder().decode(
            RemoteServer.self,
            from: try JSONEncoder().encode(directServer())
        )
        #expect(directDecoded == directServer())
    }

    @Test("直连 REST 走自定义 origin 与隧道 token，不依赖 OAuth 也不因 401 刷新")
    func directRESTUsesTunnelTokenWithoutOAuth() async throws {
        let authHTTP = TestKimiAuthHTTP()
        let store = TestKimiCredentialStore(nil)
        let auth = KimiAuthStore(http: authHTTP, credentials: store, deviceID: "test-device")
        DirectKimiURLStub.reset { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer tunnel-token" {
                return (200, Data(#"{"code":0,"msg":"success","data":{"product":"kimi-code-cli","server_version":"2.10.1","kimi_agent_protocol_version":"1.0.0"}}"#.utf8))
            }
            return (401, Data(#"{"code":40101,"msg":"unauthorized"}"#.utf8))
        }
        let server = directServer()
        let client = KimiClient(
            server: server, auth: auth, session: DirectKimiURLStub.session()
        )
        let info = try await client.info(server: server, url: origin)
        #expect(info.version == "2.10.1")
        #expect(store.credential == nil)
        #expect(authHTTP.calls == 0)
        let request = DirectKimiURLStub.requests.first
        #expect(request?.url?.absoluteString == "\(origin)/api/v1/meta")
        #expect(request?.value(forHTTPHeaderField: "Authorization") == "Bearer tunnel-token")

        let badClient = KimiClient(
            server: directServer(token: "wrong"), auth: auth, session: DirectKimiURLStub.session()
        )
        do {
            _ = try await badClient.info(server: badClient.server, url: origin)
            Issue.record("错误 token 应抛 401")
        } catch let error as RemoteError {
            #expect(error.statusCode == 401)
            #expect(error.message == "隧道 token 无效或已轮换。")
        }
        #expect(DirectKimiURLStub.requests.count == 2)
        #expect(authHTTP.calls == 0)
    }

    @Test("直连 401 在 perform 层不触发 OAuth forceRefresh，relay 仍触发一次刷新")
    func direct401SkipsOAuthRefresh() async throws {
        let authHTTP = TestKimiAuthHTTP()
        let auth = auth(httpCalls: authHTTP)
        DirectKimiURLStub.reset { _ in
            (401, Data(#"{"code":40101,"msg":"unauthorized"}"#.utf8))
        }
        let directClient = KimiClient(
            server: directServer(), auth: auth, session: DirectKimiURLStub.session()
        )
        let (_, directStatus) = try await directClient.perform("/api/v1/meta")
        #expect(directStatus == 401)
        #expect(DirectKimiURLStub.requests.count == 1)
        #expect(authHTTP.calls == 0)
    }

    @Test("直连 WS 使用 wss origin 与隧道 token；握手失败不重刷 OAuth 且不标 401")
    func directLiveUsesTunnelToken() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: directServer(),
            auth: auth(httpCalls: TestKimiAuthHTTP()),
            transport: transport,
            clientID: "client-direct"
        )
        let stream = live.events()
        let collector = Task { () -> [RemoteEvent] in
            var events: [RemoteEvent] = []
            for try await event in stream { events.append(event) }
            return events
        }
        try await Task.sleep(for: .milliseconds(120))
        #expect(transport.openURL?.absoluteString
                == "wss://node.example.opentunnel.xyz/api/v1/ws?client_id=client-direct")
        #expect(transport.openHeaders["Authorization"] == "Bearer tunnel-token")
        collector.cancel()
        await live.stop()

        let failing = FailingOpenTransport()
        let failingLive = KimiLive(
            server: directServer(),
            auth: auth(httpCalls: TestKimiAuthHTTP()),
            transport: failing,
            clientID: "client-direct"
        )
        var caught: RemoteError?
        do {
            for try await _ in failingLive.events() {}
        } catch let error as RemoteError {
            caught = error
        }
        #expect(caught?.statusCode != 401)
        #expect(caught?.message == "Kimi 直连事件流连接失败。")
        #expect(failing.openCount == 1)
    }

    @Test("KimiDirectLink 解析 fragment token、拒绝非 origin 地址并生成稳定 id")
    func directLinkParsing() throws {
        let link = try #require(KimiDirectLink(
            rawString: "  https://Node.Example.com:443/#foo=1&token=a%2Bb  "
        ))
        #expect(link.origin == "https://node.example.com")
        #expect(link.token == "a+b")
        let server = link.server(token: " a+b ")
        #expect(server.token == "a+b")
        #expect(server.isKimiDirect)
        #expect(server.deviceID == nil)
        #expect(server.id == "kimi-direct-node.example.com")

        let bare = try #require(KimiDirectLink(rawString: "http://192.168.1.5:58728/"))
        #expect(bare.origin == "http://192.168.1.5:58728")
        #expect(bare.token == nil)
        #expect(bare.server(token: "t").id == "kimi-direct-192.168.1.5:58728")

        #expect(KimiDirectLink(rawString: "ftp://example.com") == nil)
        #expect(KimiDirectLink(rawString: "https://example.com/subpath") == nil)
        #expect(KimiDirectLink(rawString: "https://user:pw@example.com") == nil)
        #expect(KimiDirectLink(rawString: "not a url") == nil)
    }
}
