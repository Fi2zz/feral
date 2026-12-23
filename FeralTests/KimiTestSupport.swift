import Foundation
import KimiKit
@testable import Feral

final class TestKimiCredentialStore: KimiCredentialStore, @unchecked Sendable {
    var credential: KimiCredential?
    init(_ credential: KimiCredential? = nil) { self.credential = credential }
    func load() throws -> KimiCredential? { credential }
    func save(_ credential: KimiCredential) throws { self.credential = credential }
    func clear() throws { credential = nil }
}

final class TestKimiAuthHTTP: KimiAuthHTTP, @unchecked Sendable {
    var response = Data(#"""
    {"access_token":"a2","refresh_token":"r2","expires_in":3600,"token_type":"Bearer"}
    """#.utf8)
    private(set) var calls = 0

    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        calls += 1
        return response
    }
}

func testKimiCredential(
    refresh: String = "refresh-1",
    expiresAt: Date = Date().addingTimeInterval(3_600)
) -> KimiCredential {
    KimiCredential(
        refreshToken: refresh,
        accessToken: "access-1",
        expiresAt: expiresAt,
        tokenType: "Bearer"
    )
}

func testKimiServer(deviceID: String = "dev-1") -> RemoteServer {
    RemoteServer(
        id: "kimi-\(deviceID)",
        name: "Mac",
        url: KimiRelay.origin,
        token: "",
        provider: .kimiCode,
        deviceID: deviceID
    )
}

func testKimiMeta(
    version: String = "2.10.1",
    capabilities: KimiCapabilities? = nil,
    experimentalFlags: [String: Bool]? = nil
) -> KimiKit.KimiMeta {
    KimiKit.KimiMeta(
        product: "kimi-code-cli",
        serverVersion: version,
        kimiAgentProtocolVersion: "1.0.0",
        capabilities: capabilities,
        experimentalFlags: experimentalFlags
    )
}

final class FakeKimiTransport: KimiTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    private var stream: AsyncThrowingStream<String, Error>?
    private var sentStorage: [String] = []
    private var openURLStorage: URL?
    private var openURLsStorage: [URL] = []
    private var openHeadersStorage: [String: String] = [:]
    private var openCountStorage = 0
    private var closeCountStorage = 0
    private var openErrorStorage: (any Error)?

    var openError: (any Error)? {
        get { lock.lock(); defer { lock.unlock() }; return openErrorStorage }
        set { lock.lock(); defer { lock.unlock() }; openErrorStorage = newValue }
    }

    var sent: [String] {
        lock.lock(); defer { lock.unlock() }
        return sentStorage
    }

    var openURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return openURLStorage
    }

    var openURLs: [URL] {
        lock.lock(); defer { lock.unlock() }
        return openURLsStorage
    }

    var openHeaders: [String: String] {
        lock.lock(); defer { lock.unlock() }
        return openHeadersStorage
    }

    var openCount: Int {
        lock.lock(); defer { lock.unlock() }
        return openCountStorage
    }

    var closeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return closeCountStorage
    }

    func open(url: URL, headers: [String: String]) async throws {
        lock.lock()
        openURLStorage = url
        openURLsStorage.append(url)
        openHeadersStorage = headers
        openCountStorage += 1
        let error = openErrorStorage
        // 每次 open 对应一条全新的底层帧流（K5 每次连接都会重新 frames()）
        let newStream = AsyncThrowingStream<String, Error> { cont in
            self.continuation = cont
        }
        self.stream = newStream
        lock.unlock()

        if let error { throw error }
    }

    func frames() -> AsyncThrowingStream<String, Error> {
        lock.lock()
        defer { lock.unlock() }
        if let stream { return stream }
        let newStream = AsyncThrowingStream<String, Error> { cont in
            self.continuation = cont
        }
        stream = newStream
        return newStream
    }

    func send(_ text: String) async throws {
        lock.lock()
        sentStorage.append(text)
        lock.unlock()
    }

    func close() async {
        recordClose()
    }

    private func recordClose() {
        lock.lock()
        closeCountStorage += 1
        lock.unlock()
    }

    func push(_ text: String) {
        lock.lock()
        let cont = continuation
        lock.unlock()
        cont?.yield(text)
    }

    func fail(_ error: any Error) {
        lock.lock()
        let cont = continuation
        self.continuation = nil
        self.stream = nil
        lock.unlock()
        cont?.finish(throwing: error)
    }

    func finish() {
        lock.lock()
        let cont = continuation
        self.continuation = nil
        self.stream = nil
        lock.unlock()
        cont?.finish(throwing: nil)
    }
}

/// 线程安全的 `RemoteEvent` 收集器。
final class RemoteEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var eventsStorage: [RemoteEvent] = []
    private var finishedStorage = false
    private var errorStorage: (any Error)?

    func append(_ event: RemoteEvent) {
        lock.lock()
        eventsStorage.append(event)
        lock.unlock()
    }

    func markFinished(error: (any Error)?) {
        lock.lock()
        finishedStorage = true
        errorStorage = error
        lock.unlock()
    }

    var events: [RemoteEvent] {
        lock.lock(); defer { lock.unlock() }
        return eventsStorage
    }

    var finished: Bool {
        lock.lock(); defer { lock.unlock() }
        return finishedStorage
    }

    var error: (any Error)? {
        lock.lock(); defer { lock.unlock() }
        return errorStorage
    }

    func clearEvents() {
        lock.lock()
        eventsStorage = []
        lock.unlock()
    }
}

@discardableResult
func consumeRemoteEvents(
    _ stream: AsyncThrowingStream<RemoteEvent, Error>,
    into recorder: RemoteEventRecorder
) -> Task<Void, Never> {
    Task {
        do {
            for try await event in stream {
                recorder.append(event)
            }
            recorder.markFinished(error: nil)
        } catch {
            recorder.markFinished(error: error)
        }
    }
}

func eventuallySync(
    timeoutMs: Int = 3_000,
    _ condition: @escaping () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(TimeInterval(timeoutMs) / 1_000)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// `KimiBridgeClient` 实时桥接测试脚手架：注入 FakeKimiTransport、收集外层 RemoteEvent、默认 HTTP 返回 500 防误触外网。
final class BridgeLiveHarness {
    let transport: FakeKimiTransport
    let recorder = RemoteEventRecorder()
    let client: KimiClient
    let server: RemoteServer
    private var consumer: Task<Void, Never>?

    init(
        server: RemoteServer = testKimiServer(),
        configuration: KimiLiveConfiguration = KimiLiveConfiguration(
            responseTimeout: 0.5,
            reconnectBaseDelay: 0.05,
            reconnectMaxDelay: 0.2,
            reconnectJitterMax: 0,
            subscribeRetryBaseDelay: 0.05,
            subscribeRetryMaxDelay: 0.2,
            subscribeRetryLongDelay: 0.5
        ),
        customTransport: FakeKimiTransport? = nil
    ) {
        MockRemoteServer.respond { _ in (500, Data()) }
        self.server = server
        let transport = customTransport ?? FakeKimiTransport()
        self.transport = transport
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        self.client = KimiClient(
            server: server, auth: auth, session: MockRemoteServer.session(),
            transport: transport, liveConfiguration: configuration
        )
        self.consumer = consumeRemoteEvents(self.client.events(server: server), into: recorder)
    }

    @discardableResult
    func start(focus: String? = "s1") async -> Bool {
        try? await Task.sleep(for: .milliseconds(30))
        if let focus {
            await client.focusSession(focus)
        }
        return await eventuallySync { self.transport.openCount >= 1 }
    }

    func push(_ text: String) {
        transport.push(text)
    }

    func waitFor(_ condition: @escaping () -> Bool) async -> Bool {
        await eventuallySync(timeoutMs: 3_000, condition)
    }

    func stop() async {
        consumer?.cancel()
        await client.stopLive()
    }
}
