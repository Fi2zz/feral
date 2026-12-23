import Foundation
import Testing
@testable import KimiKit

private struct K5TestTimeoutError: Error, CustomStringConvertible {
    var description: String { "K5 测试等待超时" }
}

private final class K5TimeoutRaceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var result: Result<T, any Error>?
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    func setWorker(_ task: Task<Void, Never>) {
        let cancelNow: Bool = lock.withLock {
            if result != nil { return true }
            worker = task
            return false
        }
        if cancelNow { task.cancel() }
    }

    func setTimer(_ task: Task<Void, Never>) {
        let cancelNow: Bool = lock.withLock {
            if result != nil { return true }
            timer = task
            return false
        }
        if cancelNow { task.cancel() }
    }

    func complete(_ newResult: Result<T, any Error>) {
        let pair: (CheckedContinuation<T, any Error>?, Task<Void, Never>?, Task<Void, Never>?)? = lock.withLock {
            guard result == nil else { return nil }
            result = newResult
            let cont = continuation
            continuation = nil
            let w = worker
            worker = nil
            let t = timer
            timer = nil
            return (cont, w, t)
        }
        guard let pair else { return }
        pair.1?.cancel()
        pair.2?.cancel()
        pair.0?.resume(with: newResult)
    }

    func wait() async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            let existing: Result<T, any Error>? = lock.withLock {
                if let result { return result }
                continuation = cont
                return nil
            }
            if let existing { cont.resume(with: existing) }
        }
    }
}

/// 即使被测方法泄漏 continuation 永不恢复，也能在限定时间内以超时失败返回，不卡死测试进程。
private func k5WithTimeout<T: Sendable>(
    _ seconds: TimeInterval = 1.0,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let box = K5TimeoutRaceBox<T>()
    let worker = Task {
        do { box.complete(.success(try await operation())) }
        catch { box.complete(.failure(error)) }
    }
    box.setWorker(worker)
    let timer = Task {
        try? await Task.sleep(for: .seconds(seconds))
        box.complete(.failure(K5TestTimeoutError()))
    }
    box.setTimer(timer)
    return try await box.wait()
}

private final class K5LiveEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [KimiLiveEvent] = []
    private var finishedStorage = false
    private var errorStorage: (any Error)?

    var events: [KimiLiveEvent] { lock.withLock { storage } }
    var finished: Bool { lock.withLock { finishedStorage } }
    var error: (any Error)? { lock.withLock { errorStorage } }

    func append(_ event: KimiLiveEvent) {
        lock.withLock { storage.append(event) }
    }

    func markFinished(error: (any Error)? = nil) {
        lock.withLock {
            finishedStorage = true
            self.errorStorage = error
        }
    }
}

private func k5Collect(
    _ stream: AsyncThrowingStream<KimiLiveEvent, Error>,
    into recorder: K5LiveEventRecorder
) -> Task<Void, Never> {
    Task {
        do {
            for try await event in stream {
                recorder.append(event)
            }
            recorder.markFinished()
        } catch {
            recorder.markFinished(error: error)
        }
    }
}

private func k5Sent(_ transport: FakeKimiTransport, type: String) -> [[String: Any]] {
    transport.sentJSONObjects.filter { ($0["type"] as? String) == type }
}

private func k5LastRequestID(_ transport: FakeKimiTransport, type: String) -> String? {
    k5Sent(transport, type: type).last?["request_id"] as? String
}

private func k5PushResponse(
    _ transport: FakeKimiTransport,
    requestID: String,
    code: Int,
    msg: String? = nil
) {
    var object: [String: Any] = ["type": "response", "request_id": requestID, "code": code]
    if let msg { object["msg"] = msg }
    guard let data = try? JSONSerialization.data(withJSONObject: object),
          let text = String(data: data, encoding: .utf8) else { return }
    transport.push(text)
}

private func k5AckLastSubscribe(_ transport: FakeKimiTransport, code: Int = 0, msg: String? = nil) -> String? {
    guard let id = k5LastRequestID(transport, type: "subscribe") else { return nil }
    k5PushResponse(transport, requestID: id, code: code, msg: msg)
    return id
}

private func k5Config(
    staleThreshold: TimeInterval = 25,
    watchdogInterval: TimeInterval = 60,
    responseTimeout: TimeInterval = 0.3,
    reconnectBaseDelay: TimeInterval = 0.02,
    reconnectMaxDelay: TimeInterval = 0.2,
    reconnectJitterMax: TimeInterval = 0,
    subscribeRetryBaseDelay: TimeInterval = 0.03
) -> KimiLiveConfiguration {
    KimiLiveConfiguration(
        staleThreshold: staleThreshold,
        watchdogInterval: watchdogInterval,
        responseTimeout: responseTimeout,
        reconnectBaseDelay: reconnectBaseDelay,
        reconnectMaxDelay: reconnectMaxDelay,
        reconnectJitterMax: reconnectJitterMax,
        subscribeRetryBaseDelay: subscribeRetryBaseDelay
    )
}

private func k5RelayEndpoint(host: String = "code-rc.kimi.com") -> KimiServerEndpoint {
    KimiServerEndpoint(origin: "https://\(host)", deviceID: "dev-1")
}

private func k5TokenProvider(_ token: String = "refresh-1") -> @Sendable (Bool) async throws -> String {
    { _ in token }
}

private func k5HasConnected(_ recorder: K5LiveEventRecorder) -> Bool {
    recorder.events.contains(.connected)
}

private func k5ConnectedCount(_ recorder: K5LiveEventRecorder) -> Int {
    recorder.events.filter { $0 == .connected }.count
}

private func k5TaskOutputs(_ recorder: K5LiveEventRecorder) -> [(sessionID: String, agentID: String, taskID: String, offset: Int, text: String, contiguous: Bool)] {
    recorder.events.compactMap { event in
        if case let .taskOutput(sessionID, agentID, taskID, offset, text, contiguous) = event {
            return (sessionID, agentID, taskID, offset, text, contiguous)
        }
        return nil
    }
}

private final class K5ForceFlagLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []
    func append(_ value: Bool) { lock.withLock { values.append(value) } }
    var snapshot: [Bool] { lock.withLock { values } }
}

/// 每次 frames() 都立即正常 EOF 的 transport（复现 K2-fix 后已结束流语义）。
private final class K5ImmediateEOFTransport: KimiTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var opens = 0
    private var sends: [String] = []

    var openCount: Int { lock.withLock { opens } }

    func open(url: URL, headers: [String: String]) async throws {
        lock.withLock { opens += 1 }
    }

    func frames() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish()
        }
    }

    func send(_ text: String) async throws {
        lock.withLock { sends.append(text) }
    }

    func close() async {}
}

@Suite("K5 KimiLiveClient 连接 / 订阅 / 任务 / 看门狗")
struct KimiLiveClientTests {
    @Test("relay URL 与 .ai 域名构造正确，Authorization 带 Bearer，绝不带 Sec-WebSocket-Protocol 或自定义 Origin")
    func relayURLAndHeaders() async throws {
        for host in ["code-rc.kimi.com", "code-rc.kimi.ai"] {
            let transport = FakeKimiTransport()
            let client = KimiLiveClient(
                endpoint: k5RelayEndpoint(host: host),
                transport: transport,
                tokenProvider: k5TokenProvider("refresh-secret"),
                clientID: "client id/1",
                configuration: k5Config()
            )
            let recorder = K5LiveEventRecorder()
            let consumer = k5Collect(client.events(), into: recorder)
            await client.setFocus("s1")
            await client.start()
            #expect(await eventually(timeout: 1) { k5HasConnected(recorder) })
            await client.stop()
            consumer.cancel()

            let url = try #require(transport.openURL)
            #expect(url.scheme == "wss")
            #expect(url.host == host)
            #expect(url.path == "/devices/dev-1/api/v1/ws")
            #expect(url.query?.contains("client_id=") == true)
            #expect(transport.openURL?.absoluteString.hasPrefix("wss://\(host)/devices/dev-1/api/v1/ws?client_id=") == true)
            #expect(transport.openHeaders["Authorization"] == "Bearer refresh-secret")
            #expect(!transport.openHeaders.keys.contains { $0.lowercased() == "sec-websocket-protocol" })
            #expect(transport.openHeaders["Origin"] == nil)
        }
    }

    @Test("direct 保留路径前缀与 ws scheme；directToken 优先，无 directToken 时默认绝不发云端 token")
    func directURLAndTokenIsolation() async {
        // 1) 有 directToken：即使外部误传云端 tokenProvider 也优先 directToken
        let t1 = FakeKimiTransport()
        let c1 = KimiLiveClient(
            endpoint: KimiServerEndpoint(origin: "http://127.0.0.1:1234/prefix/", directToken: "lan-token"),
            transport: t1,
            tokenProvider: k5TokenProvider("CLOUD-TOKEN-SHOULD-NOT-LEAK"),
            clientID: "c1",
            configuration: k5Config()
        )
        await c1.start()
        _ = await eventually(timeout: 1) { t1.openCount == 1 }
        await c1.stop()
        #expect(t1.openURL?.absoluteString.hasPrefix("ws://127.0.0.1:1234/prefix/api/v1/ws") == true)
        #expect(t1.openHeaders["Authorization"] == "Bearer lan-token")
        #expect(!t1.openHeaders.keys.contains { $0.lowercased() == "sec-websocket-protocol" })

        // 2) 无 directToken、无显式 tokenProvider：不发 Authorization（绝不默认调 KimiAuthStore 发云端 refresh token）
        let t2 = FakeKimiTransport()
        let c2 = KimiLiveClient(
            endpoint: KimiServerEndpoint(origin: "http://127.0.0.1:1234/prefix"),
            transport: t2,
            tokenProvider: nil,
            clientID: "c2",
            configuration: k5Config()
        )
        await c2.start()
        _ = await eventually(timeout: 1) { t2.openCount == 1 }
        await c2.stop()
        #expect(t2.openURL?.scheme == "ws")
        #expect(t2.openURL?.path == "/prefix/api/v1/ws")
        #expect(t2.openHeaders["Authorization"] == nil)

        // 3) 无 directToken、调用方显式给直连 tokenProvider：允许携带该 provider 返回的 token
        let t3 = FakeKimiTransport()
        let c3 = KimiLiveClient(
            endpoint: KimiServerEndpoint(origin: "https://lan.example/kimi"),
            transport: t3,
            tokenProvider: k5TokenProvider("explicit-direct-token"),
            clientID: "c3",
            configuration: k5Config()
        )
        await c3.start()
        _ = await eventually(timeout: 1) { t3.openCount == 1 }
        await c3.stop()
        #expect(t3.openURL?.absoluteString.hasPrefix("wss://lan.example/kimi/api/v1/ws") == true)
        #expect(t3.openHeaders["Authorization"] == "Bearer explicit-direct-token")
    }

    @Test("transport.open 未成功返回前不发 .connected，第一次 open 挂起时仍无 connected")
    func connectedOnlyAfterOpenReturns() async throws {
        let transport = FakeKimiTransport()
        transport.onOpen = { _, _ in
            try await Task.sleep(for: .milliseconds(100))
        }
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()

        _ = await eventually(timeout: 1) { transport.openCount == 1 }
        #expect(!k5HasConnected(recorder))
        #expect(await !client.statusSnapshot().opened)
        #expect(k5Sent(transport, type: "subscribe").isEmpty)

        #expect(await eventually(timeout: 1) { k5HasConnected(recorder) })
        #expect(await client.statusSnapshot().opened)
        #expect(!k5Sent(transport, type: "subscribe").isEmpty)

        await client.stop()
        consumer.cancel()
    }

    @Test("open 非 401 失败不闪 connected，恢复后重连成功；非法端点不发起 open 也不死循环")
    func openFailureAndInvalidEndpoint() async throws {
        let transport = FakeKimiTransport()
        transport.openError = KimiWSError.handshakeFailed(status: 502, message: "bad gateway")
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(reconnectBaseDelay: 0.03)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.start()

        _ = await eventually(timeout: 1) { transport.openCount >= 1 }
        #expect(!k5HasConnected(recorder))
        _ = await eventually(timeout: 1) { transport.openCount >= 2 }
        #expect(!k5HasConnected(recorder))
        #expect(recorder.events.contains { if case .reconnecting = $0 { return true }; return false })

        transport.openError = nil
        #expect(await eventually(timeout: 1) { k5HasConnected(recorder) })
        #expect(transport.openCount >= 3)
        await client.stop()
        consumer.cancel()

        let badTransport = FakeKimiTransport()
        let badClient = KimiLiveClient(
            endpoint: KimiServerEndpoint(origin: "https://evil.example", deviceID: "d1"),
            transport: badTransport,
            tokenProvider: k5TokenProvider(),
            configuration: k5Config(reconnectBaseDelay: 0.01)
        )
        let badRecorder = K5LiveEventRecorder()
        let badConsumer = k5Collect(badClient.events(), into: badRecorder)
        await badClient.start()
        _ = await eventually(timeout: 1) { badRecorder.events.contains { if case .disconnected = $0 { return true }; return false } }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(badTransport.openCount == 0)
        #expect(!k5HasConnected(badRecorder))
        #expect(await !badClient.statusSnapshot().openRequested)
        await badClient.stop()
        badConsumer.cancel()
    }

    @Test("ping 立即回 pong 且无 request_id，所有非 pong 上行都有非空 request_id，任意帧刷新 lastFrameAt")
    func pingPongAndRequestIDs() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        _ = k5AckLastSubscribe(transport)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })

        // response ack 已经刷新过 lastFrameAt（任意帧都刷新）
        let frameAfterResponseOptional = await client.statusSnapshot().lastFrameAt
        let frameAfterResponse = try #require(frameAfterResponseOptional)
        try? await Task.sleep(for: .milliseconds(15))
        transport.push(#"{"type":"ping","nonce":"n-1"}"#)
        #expect(await eventually(timeout: 1) { !k5Sent(transport, type: "pong").isEmpty })
        let pong = try #require(k5Sent(transport, type: "pong").first)
        #expect(pong["nonce"] as? String == "n-1")
        #expect(pong["request_id"] == nil)
        let firstFrameAtOptional = await client.statusSnapshot().lastFrameAt
        let firstFrameAt = try #require(firstFrameAtOptional)
        #expect(firstFrameAt > frameAfterResponse)

        try? await Task.sleep(for: .milliseconds(15))
        transport.push(#"{"type":"pong"}"#)
        #expect(await eventually(timeout: 1) {
            await client.statusSnapshot().lastFrameAt.map { $0 > firstFrameAt } ?? false
        })

        transport.push(#"{"type":"context","session_id":"s1","context_tokens":55}"#)
        #expect(await eventually(timeout: 1) {
            recorder.events.contains { if case .frame(.context) = $0 { return true }; return false }
        })

        for object in transport.sentJSONObjects {
            let type = object["type"] as? String
            if type != "pong" {
                #expect((object["request_id"] as? String)?.isEmpty == false)
            }
        }

        await client.stop()
        consumer.cancel()
    }

    @Test("focus 订阅 main、ack 后 subscriptionAcknowledged=true，addAgents 只发未订增量，removeAgents 发退订且不动 main")
    func subscribeAndIncrementalAgents() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()

        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        let firstSub = k5Sent(transport, type: "subscribe")[0]
        #expect(firstSub["session_id"] as? String == "s1")
        #expect(firstSub["agent_ids"] as? [String] == ["main"])
        #expect(await !client.statusSnapshot().subscriptionAcknowledged)
        #expect(await client.statusSnapshot().subscriptionPending)

        _ = k5AckLastSubscribe(transport, code: 0)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })
        #expect(await !client.statusSnapshot().subscriptionPending)
        #expect(recorder.events.contains(.subscriptionAcknowledged(sessionID: "s1")))

        await client.addAgents(["a1", "main", "", "a1"])
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").count == 2 }
        #expect(k5Sent(transport, type: "subscribe").last?["agent_ids"] as? [String] == ["a1"])
        _ = k5AckLastSubscribe(transport, code: 0)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscribedAgentCount == 2 })

        // 已订阅的重复 addAgents 不重发
        await client.addAgents(["a1"])
        try? await Task.sleep(for: .milliseconds(50))
        #expect(k5Sent(transport, type: "subscribe").count == 2)

        // 部分新增只发本次未订阅部分
        await client.addAgents(["a1", "a3"])
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").count == 3 }
        #expect(k5Sent(transport, type: "subscribe").last?["agent_ids"] as? [String] == ["a3"])
        _ = k5AckLastSubscribe(transport, code: 0)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscribedAgentCount == 3 }

        await client.removeAgents(["a1", "main"])
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "unsubscribe").isEmpty }
        let unsub = try #require(k5Sent(transport, type: "unsubscribe").last)
        #expect(unsub["session_id"] as? String == "s1")
        #expect(unsub["agent_ids"] as? [String] == ["a1"])
        #expect((unsub["request_id"] as? String)?.isEmpty == false)

        await client.stop()
        consumer.cancel()
    }

    @Test("切换 focus 先不带 agent_ids 退订旧整个 session 再订阅新 session；nil focus 保留 WS 全局连接")
    func focusSwitchAndNil() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged }
        await client.addAgents(["sub-s1"])
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").count == 2 }
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscribedAgentCount == 2 }

        await client.setFocus("s2")
        #expect(await client.statusSnapshot().focusedSessionID == "s2")
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").contains { $0["session_id"] as? String == "s2" } }

        let objects = transport.sentJSONObjects
        let unsubIndex = try #require(objects.firstIndex { ($0["type"] as? String) == "unsubscribe" && ($0["session_id"] as? String) == "s1" })
        let subS2Index = try #require(objects.firstIndex { ($0["type"] as? String) == "subscribe" && ($0["session_id"] as? String) == "s2" })
        #expect(unsubIndex < subS2Index)
        #expect(objects[unsubIndex]["agent_ids"] == nil) // 整个旧 session 退订，不带 agent_ids
        #expect(objects[subS2Index]["agent_ids"] as? [String] == ["main"]) // 不带 s1 的子代理
        #expect(await !client.statusSnapshot().subscriptionAcknowledged)

        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged }

        let subsBeforeNil = k5Sent(transport, type: "subscribe").count
        await client.setFocus(nil)
        _ = await eventually(timeout: 1) {
            k5Sent(transport, type: "unsubscribe").contains { $0["session_id"] as? String == "s2" }
        }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(k5Sent(transport, type: "subscribe").count == subsBeforeNil)
        #expect(transport.openCount == 1) // 全局连接保持
        #expect(await client.statusSnapshot().focusedSessionID == nil)
        #expect(await !client.statusSnapshot().subscriptionAcknowledged)
        transport.push(#"{"type":"ping"}"#)
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "pong").count >= 1 }

        await client.stop()
        consumer.cancel()
    }

    @Test("传入 scoped sessionID 时用 resolveScope 拆出纯根 session_id，不带 :: 上 WS")
    func scopedSessionIDResolved() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s-root::btw-1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        let sub = try #require(k5Sent(transport, type: "subscribe").first)
        #expect(sub["session_id"] as? String == "s-root")
        #expect((sub["agent_ids"] as? [String])?.contains("btw-1") == true)
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged }

        let stop = Task {
            try await client.stopTask(sessionID: "s-root::btw-2", agentID: "btw-2", taskID: "t1")
        }
        #expect(await eventually(timeout: 1) { !k5Sent(transport, type: "task.stop").isEmpty })
        let stopMsg = try #require(k5Sent(transport, type: "task.stop").first)
        #expect(stopMsg["session_id"] as? String == "s-root")
        #expect(stopMsg["agent_id"] as? String == "btw-2")
        #expect((stopMsg["request_id"] as? String)?.isEmpty == false)
        k5PushResponse(transport, requestID: stopMsg["request_id"] as! String, code: 0)
        _ = try await k5WithTimeout(1) { try await stop.value }

        await client.stop()
        consumer.cancel()
    }

    @Test("断线（含 frames 正常 EOF 结束与抛错）自动重连，并一次性全量重订 main + 子代理/btw desired 集合")
    func reconnectRestoresAllDesiredAgents() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(reconnectBaseDelay: 0.02)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged }
        await client.addAgents(["a1", "btw-2"])
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").count == 2 }
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscribedAgentCount == 3 }

        // 1) 正常 EOF 结束流也必须走断线重连（不能当作永久结束，也不能 tight loop）
        transport.finish()
        #expect(await eventually(timeout: 1) { transport.openCount == 2 && k5ConnectedCount(recorder) == 2 })
        #expect(recorder.events.contains { if case .disconnected = $0 { return true }; return false })

        let subsAfterReconnect = k5Sent(transport, type: "subscribe")
        let secondGenFirstSub = try #require(subsAfterReconnect.last)
        #expect(secondGenFirstSub["session_id"] as? String == "s1")
        #expect(secondGenFirstSub["agent_ids"] as? [String] == ["main", "a1", "btw-2"])
        #expect(secondGenFirstSub["request_id"] as? String != k5Sent(transport, type: "subscribe")[0]["request_id"] as? String)
        // 重连后订阅未 ack 前 subscribed 集合已重置、ack 标志已复位
        #expect(await client.statusSnapshot().subscribedAgentCount == 0)
        #expect(await !client.statusSnapshot().subscriptionAcknowledged)

        // 2) 抛错断流同样重连恢复
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged }
        transport.fail(KimiWSError.receiveFailed("connection lost"))
        #expect(await eventually(timeout: 1) { transport.openCount == 3 && k5ConnectedCount(recorder) == 3 })
        #expect(k5Sent(transport, type: "subscribe").last?["agent_ids"] as? [String] == ["main", "a1", "btw-2"])

        await client.stop()
        consumer.cancel()
    }

    @Test("frames() 每次都立即结束的空流按退避重连，绝不形成 tight loop")
    func immediateEOFStreamHasBackoff() async throws {
        let transport = K5ImmediateEOFTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(reconnectBaseDelay: 0.05, reconnectMaxDelay: 0.05, reconnectJitterMax: 0)
        )
        await client.start()
        try? await Task.sleep(for: .milliseconds(280))
        let count = transport.openCount
        await client.stop()
        #expect(count >= 2, "应在退避后重试过，实际 \(count)")
        #expect(count <= 8, "退避失效导致 tight loop？280ms 内 open 了 \(count) 次")
    }

    @Test("临时订阅失败（50001）不 finish 流、不拉黑 agent，按退避重试剩余未订阅集合直至成功")
    func temporarySubscribeFailureRetries() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(subscribeRetryBaseDelay: 0.03)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        let firstID = try #require(k5LastRequestID(transport, type: "subscribe"))

        k5PushResponse(transport, requestID: firstID, code: 50001, msg: "temporarily unavailable")
        #expect(await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").count >= 2 })
        #expect(!recorder.finished)
        #expect(recorder.error == nil)
        #expect(await client.statusSnapshot().opened)
        #expect(transport.openCount == 1)
        let retrySub = k5Sent(transport, type: "subscribe")[1]
        #expect(retrySub["agent_ids"] as? [String] == ["main"])
        #expect(retrySub["request_id"] as? String != firstID)

        _ = k5AckLastSubscribe(transport, code: 0)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })
        #expect(await !client.statusSnapshot().subscriptionPending)

        // 子代理批次临时失败后只补缺该子代理，不永久拉黑
        await client.addAgents(["agent-r"])
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").count >= 3 }
        let incID = try #require(k5LastRequestID(transport, type: "subscribe"))
        k5PushResponse(transport, requestID: incID, code: 50001, msg: "try again")
        #expect(await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").count >= 4 })
        #expect(k5Sent(transport, type: "subscribe").last?["agent_ids"] as? [String] == ["agent-r"])
        _ = k5AckLastSubscribe(transport, code: 0)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscribedAgentCount == 2 })
        #expect(!recorder.finished)

        await client.stop()
        consumer.cancel()
    }

    @Test("订阅重试退避表精确：前 8 次 min(4s, 0.25*2^n)，第 9 次起固定 30s；重连事件 backoff 与 attempt 一致")
    func backoffFormulas() async throws {
        let config = KimiLiveConfiguration()
        let expected = [0.25, 0.5, 1.0, 2.0, 4.0, 4.0, 4.0, 4.0]
        for (index, value) in expected.enumerated() {
            #expect(KimiLiveClient.subscribeRetryDelay(attempt: index, configuration: config) == value)
        }
        #expect(KimiLiveClient.subscribeRetryDelay(attempt: 8, configuration: config) == 30.0)
        #expect(KimiLiveClient.subscribeRetryDelay(attempt: 30, configuration: config) == 30.0)

        // 连续 open 失败：reconnectJitterMax=0 时 delay = min(max, base * 2^min(attempt,6))
        let transport = FakeKimiTransport()
        transport.openError = KimiWSError.receiveFailed("network down")
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(reconnectBaseDelay: 0.02, reconnectMaxDelay: 0.2)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.start()
        #expect(await eventually(timeout: 1) {
            recorder.events.filter { if case .reconnecting = $0 { return true }; return false }.count >= 3
        })
        let reconnectEvents: [(Int, TimeInterval)] = recorder.events.compactMap {
            if case let .reconnecting(attempt, delay) = $0 { return (attempt, delay) }
            return nil
        }
        #expect(reconnectEvents[0].0 == 0 && abs(reconnectEvents[0].1 - 0.02) < 0.0001)
        #expect(reconnectEvents[1].0 == 1 && abs(reconnectEvents[1].1 - 0.04) < 0.0001)
        #expect(reconnectEvents[2].0 == 2 && abs(reconnectEvents[2].1 - 0.08) < 0.0001)
        #expect(!k5HasConnected(recorder))
        await client.stop()
        consumer.cancel()
    }

    @Test("永久订阅失败码 40001/40401/40930 发 subscriptionRejected、不重试、不断 WS；增量拒绝不抹掉 main 已 ack 状态")
    func permanentSubscribeRejections() async throws {
        for code in [40001, 40401, 40930] {
            let transport = FakeKimiTransport()
            let client = KimiLiveClient(
                endpoint: k5RelayEndpoint(),
                transport: transport,
                tokenProvider: k5TokenProvider(),
                clientID: "c",
                configuration: k5Config(subscribeRetryBaseDelay: 0.02)
            )
            let recorder = K5LiveEventRecorder()
            let consumer = k5Collect(client.events(), into: recorder)
            let sessionID = "s-\(code)"
            await client.setFocus(sessionID)
            await client.start()
            _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
            let reqID = try #require(k5LastRequestID(transport, type: "subscribe"))

            k5PushResponse(transport, requestID: reqID, code: code, msg: "rejected-\(code)")
            #expect(await eventually(timeout: 1) {
                recorder.events.contains {
                    if case let .subscriptionRejected(sid, c, message) = $0 {
                        return sid == sessionID && c == code && message == "rejected-\(code)"
                    }
                    return false
                }
            })
            #expect(await !client.statusSnapshot().subscriptionAcknowledged)
            #expect(await !client.statusSnapshot().subscriptionPending)

            try? await Task.sleep(for: .milliseconds(120))
            #expect(k5Sent(transport, type: "subscribe").count == 1, "code \(code) 永久失败不得重试")
            #expect(!recorder.finished)
            #expect(await client.statusSnapshot().opened)
            #expect(transport.openCount == 1)

            // WS 仍可用于其它功能
            transport.push(#"{"type":"ping"}"#)
            _ = await eventually(timeout: 1) { !k5Sent(transport, type: "pong").isEmpty }
            transport.push(#"{"type":"context","session_id":"s1","context_tokens":9}"#)
            _ = await eventually(timeout: 1) {
                recorder.events.contains { if case .frame(.context) = $0 { return true }; return false }
            }

            await client.stop()
            consumer.cancel()
        }

        // main 已成功订阅后，某个 btw agent 增量订阅永久失败：main 的 subscriptionAcknowledged 仍保持 true
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(subscribeRetryBaseDelay: 0.02)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged }

        await client.addAgents(["bad-agent"])
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").count == 2 }
        let badReq = try #require(k5LastRequestID(transport, type: "subscribe"))
        k5PushResponse(transport, requestID: badReq, code: 40930, msg: "agent closed")
        _ = await eventually(timeout: 1) {
            recorder.events.contains { if case .subscriptionRejected = $0 { return true }; return false }
        }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(k5Sent(transport, type: "subscribe").count == 2)
        #expect(await client.statusSnapshot().subscriptionAcknowledged)

        await client.stop()
        consumer.cancel()
    }

    @Test("subscribe 的 send 抛错立即清理 pending batch，subscriptionPending 不会卡死为 true")
    func subscribeSendErrorCleansPending() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(subscribeRetryBaseDelay: 0.4)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged }

        // 上行经串行队列发送：send 抛错被异步结算后 batch 立即移除，在退避窗口内 subscriptionPending 为 false 且尚未重发
        transport.sendError = KimiWSError.notOpen
        await client.addAgents(["will-fail-send"])
        #expect(await eventually(timeout: 1) { await !client.statusSnapshot().subscriptionPending })
        #expect(k5Sent(transport, type: "subscribe").count == 1)

        // 清掉本次失败 desired（避免其退避重试混入下一步断言），恢复正常后后续增量正常订阅
        await client.removeAgents(["will-fail-send"])
        transport.sendError = nil
        await client.addAgents(["after-recovery"])
        _ = await eventually(timeout: 1) {
            k5Sent(transport, type: "subscribe").last?["agent_ids"] as? [String] == ["after-recovery"]
        }
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscribedAgentCount == 2 }
        #expect(await !client.statusSnapshot().subscriptionPending)

        await client.stop()
        consumer.cancel()
    }

    @Test("subscribe ack 超时自动清理 pending 并安排重试（不留永久 pending）")
    func subscribeTimeoutRetries() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(responseTimeout: 0.05, subscribeRetryBaseDelay: 0.2)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        #expect(await client.statusSnapshot().subscriptionPending)

        // 0.05s 超时先清 pending，重试 0.2s 后才发出：窗口内 subscriptionPending 必为 false
        #expect(await eventually(timeout: 1) {
            await !client.statusSnapshot().subscriptionPending
        })
        #expect(k5Sent(transport, type: "subscribe").count == 1)

        // 重试发出并最终 ack 成功
        #expect(await eventually(timeout: 1) { k5Sent(transport, type: "subscribe").count >= 2 })
        let firstReq = k5Sent(transport, type: "subscribe")[0]["request_id"] as? String
        let retryReq = try #require(k5LastRequestID(transport, type: "subscribe"))
        #expect(retryReq != firstReq)
        k5PushResponse(transport, requestID: retryReq, code: 0)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })
        #expect(await !client.statusSnapshot().subscriptionPending)

        await client.stop()
        consumer.cancel()
    }

    @Test("手动 checkWatchdog(now:)：25s 无帧主动断开重连，未超阈值或 ping 刷新 lastFrameAt 不误触发")
    func manualWatchdog() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(staleThreshold: 25, watchdogInterval: 60)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.start()
        #expect(await eventually(timeout: 1) { k5HasConnected(recorder) })

        // 连接后收到 ping 刷新 lastFrameAt
        transport.push(#"{"type":"ping"}"#)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().lastFrameAt != nil })
        let frameAtOptional = await client.statusSnapshot().lastFrameAt
        let frameAt = try #require(frameAtOptional)

        await client.checkWatchdog(now: frameAt.addingTimeInterval(24))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(transport.openCount == 1)

        await client.checkWatchdog(now: frameAt.addingTimeInterval(26))
        #expect(await eventually(timeout: 1) { transport.openCount == 2 && k5ConnectedCount(recorder) == 2 })
        #expect(recorder.events.contains { if case .disconnected = $0 { return true }; return false })

        // 刚重连后未收到帧，以 connectedAt 为基准也能在 26s 后触发看门狗
        await client.checkWatchdog(now: Date())
        try? await Task.sleep(for: .milliseconds(30))
        #expect(transport.openCount == 2)
        let now = Date().addingTimeInterval(26)
        await client.checkWatchdog(now: now)
        #expect(await eventually(timeout: 1) { transport.openCount == 3 })

        await client.stop()
        consumer.cancel()
    }

    @Test("内置 watchdog timer 到点自动触发重连；stop 后定时器与重连全部停止")
    func realWatchdogTimerTriggers() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(staleThreshold: 0.08, watchdogInterval: 0.03, reconnectBaseDelay: 0.02)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.start()
        #expect(await eventually(timeout: 1.5) { transport.openCount >= 2 && k5ConnectedCount(recorder) >= 2 })

        await client.stop()
        #expect(await eventually(timeout: 1) { recorder.finished })
        let openAfterStop = transport.openCount
        try? await Task.sleep(for: .milliseconds(150))
        #expect(transport.openCount == openAfterStop)
        consumer.cancel()
    }

    @Test("task.watch / unwatch 字段完整、tail_bytes 钳制 1024...1MiB、真实 agent_id、ack 超时清理")
    func watchAndUnwatch() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { k5HasConnected(recorder) }
        _ = k5AckLastSubscribe(transport, code: 0)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })

        await client.watchTask(sessionID: "s1", agentID: "sub-1", taskID: "t-small", tailBytes: 10)
        await client.watchTask(sessionID: "s1", agentID: "sub-1", taskID: "t-big", tailBytes: 5_000_000)
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "task.watch").count == 2 }
        let watches = k5Sent(transport, type: "task.watch")
        #expect(watches[0]["session_id"] as? String == "s1")
        #expect(watches[0]["agent_id"] as? String == "sub-1")
        #expect(watches[0]["task_id"] as? String == "t-small")
        #expect(watches[0]["tail_bytes"] as? Int == 1024)
        #expect(watches[0]["since_offset"] == nil)
        #expect(watches[1]["tail_bytes"] as? Int == 1_048_576)

        // watch ack 也清理 pending，不影响 subscriptionPending
        if let id = watches[0]["request_id"] as? String {
            k5PushResponse(transport, requestID: id, code: 0)
        }
        #expect(await !client.statusSnapshot().subscriptionPending)

        await client.unwatchTask(sessionID: "s1", agentID: "sub-1", taskID: "t-small")
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "task.unwatch").isEmpty }
        let unwatch = try #require(k5Sent(transport, type: "task.unwatch").last)
        #expect(unwatch["session_id"] as? String == "s1")
        #expect(unwatch["agent_id"] as? String == "sub-1")
        #expect(unwatch["task_id"] as? String == "t-small")
        #expect((unwatch["request_id"] as? String)?.isEmpty == false)

        await client.stop()
        consumer.cancel()
    }

    @Test("task.stop 只认匹配 request_id 且 code==0 的 response；非 0 抛带 code 的 KimiError")
    func stopTaskWaitsForMatchingResponse() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { k5HasConnected(recorder) }

        let stop = Task { try await client.stopTask(sessionID: "s1", agentID: "sub-7", taskID: "sh-1") }
        #expect(await eventually(timeout: 1) { !k5Sent(transport, type: "task.stop").isEmpty })
        let frame = try #require(k5Sent(transport, type: "task.stop").first)
        #expect(frame["agent_id"] as? String == "sub-7")
        #expect(frame["session_id"] as? String == "s1")
        #expect(frame["task_id"] as? String == "sh-1")
        let requestID = try #require(frame["request_id"] as? String)

        // 其它 request_id 的响应不唤醒本请求
        k5PushResponse(transport, requestID: "some-other-id", code: 50001)
        do {
            _ = try await k5WithTimeout(0.06) { try await stop.value }
            Issue.record("收到不匹配的 request_id 时 stopTask 不应提前返回")
        } catch is K5TestTimeoutError {
            // 预期：仍在等待自己的 request_id
        }

        k5PushResponse(transport, requestID: requestID, code: 0)
        _ = try await k5WithTimeout(1) { try await stop.value }

        // 非 0 code 抛 KimiError 带 code
        let failStop = Task { () -> Result<Void, any Error> in
            do {
                try await client.stopTask(sessionID: "s1", agentID: "sub-7", taskID: "sh-2")
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        #expect(await eventually(timeout: 1) { k5Sent(transport, type: "task.stop").count >= 2 })
        let secondID = try #require(k5Sent(transport, type: "task.stop").last?["request_id"] as? String)
        k5PushResponse(transport, requestID: secondID, code: 50001, msg: "拒绝停止")
        let failedResult = try await k5WithTimeout(1) { await failStop.value }
        if case let .failure(error) = failedResult {
            #expect((error as? KimiError)?.code == 50001)
            #expect(error.localizedDescription.contains("50001"))
        } else {
            Issue.record("code 50001 应抛错")
        }

        await client.stop()
        consumer.cancel()
    }

    @Test("task.background 等 response；40933 不可 detach 抛 KimiError code 40933")
    func backgroundTaskCodes() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { k5HasConnected(recorder) }

        let okTask = Task { try await client.backgroundTask(sessionID: "s1", agentID: "sub-b", taskID: "t-bg1") }
        #expect(await eventually(timeout: 1) { k5Sent(transport, type: "task.background").count == 1 })
        let first = k5Sent(transport, type: "task.background")[0]
        #expect(first["agent_id"] as? String == "sub-b")
        #expect(first["task_id"] as? String == "t-bg1")
        k5PushResponse(transport, requestID: first["request_id"] as! String, code: 0)
        _ = try await k5WithTimeout(1) { try await okTask.value }

        let detachTask = Task { () -> Result<Void, any Error> in
            do {
                try await client.backgroundTask(sessionID: "s1", agentID: "sub-b", taskID: "t-bg2")
                return .success(())
            } catch { return .failure(error) }
        }
        #expect(await eventually(timeout: 1) { k5Sent(transport, type: "task.background").count == 2 })
        let secondID = try #require(k5Sent(transport, type: "task.background")[1]["request_id"] as? String)
        k5PushResponse(transport, requestID: secondID, code: 40933, msg: "不可分离")
        let result = try await k5WithTimeout(1) { await detachTask.value }
        if case let .failure(error) = result {
            #expect((error as? KimiError)?.code == 40933)
        } else {
            Issue.record("40933 应抛 KimiError")
        }

        await client.stop()
        consumer.cancel()
    }

    @Test("task.stop 超时抛错（配小 responseTimeout），超时后迟到 response 安全忽略且后续请求正常")
    func stopTaskTimeout() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(responseTimeout: 0.1)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { k5HasConnected(recorder) }

        do {
            try await k5WithTimeout(1.0) {
                try await client.stopTask(sessionID: "s1", agentID: "main", taskID: "never-ack")
            }
            Issue.record("没有 response 应超时抛错")
        } catch {
            #expect(error is KimiError)
            #expect(error.localizedDescription.contains("超时"))
        }
        #expect(k5Sent(transport, type: "task.stop").count == 1)
        if let lateID = k5Sent(transport, type: "task.stop")[0]["request_id"] as? String {
            k5PushResponse(transport, requestID: lateID, code: 0)
        }

        // 后续新请求仍正常完成
        let next = Task { try await client.stopTask(sessionID: "s1", agentID: "main", taskID: "after-timeout") }
        #expect(await eventually(timeout: 1) { k5Sent(transport, type: "task.stop").count == 2 })
        if let id = k5Sent(transport, type: "task.stop")[1]["request_id"] as? String {
            k5PushResponse(transport, requestID: id, code: 0)
        }
        _ = try await k5WithTimeout(1) { try await next.value }

        await client.stop()
        consumer.cancel()
    }

    @Test("连接断开时挂起的 stopTask 立即失败（不等满 5s），send 抛错也立即清理 pending")
    func stopTaskFailsOnDisconnectAndSendError() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(responseTimeout: 5, reconnectBaseDelay: 0.05)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { k5HasConnected(recorder) }

        let pendingStop = Task { try await client.stopTask(sessionID: "s1", agentID: "sub-x", taskID: "t9") }
        #expect(await eventually(timeout: 1) { !k5Sent(transport, type: "task.stop").isEmpty })
        transport.fail(KimiWSError.receiveFailed("closed"))
        do {
            _ = try await k5WithTimeout(0.5) { try await pendingStop.value }
            Issue.record("连接断开时挂起的 stopTask 应立即失败")
        } catch is K5TestTimeoutError {
            Issue.record("stopTask 挂起超过 0.5s（未在断线时立即失败）")
        } catch {
            // 预期立即抛错
        }

        // 等重连恢复后测 send 抛错立即返回
        #expect(await eventually(timeout: 1) { transport.openCount >= 2 && k5ConnectedCount(recorder) >= 2 })
        transport.sendError = KimiWSError.notOpen
        do {
            try await k5WithTimeout(0.5) {
                try await client.stopTask(sessionID: "s1", agentID: "sub-x", taskID: "t10")
            }
            Issue.record("send 抛错应立即抛出")
        } catch is K5TestTimeoutError {
            Issue.record("send 抛错后 stopTask 不应卡住")
        } catch {
            #expect((error as? KimiWSError) == .notOpen)
        }
        transport.sendError = nil

        await client.stop()
        consumer.cancel()
    }

    @Test("task.output 首块任意 offset 作基线、UTF-8 字节偏移精确、跳号 contiguous=false、重连带 since_offset 重订")
    func taskOutputContiguityAndResubscribe() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(reconnectBaseDelay: 0.02)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        _ = k5AckLastSubscribe(transport)
        _ = await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged }

        await client.watchTask(sessionID: "s1", agentID: "sub-out", taskID: "task-o")
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "task.watch").count == 1 }

        // 首块 offset=100 任意值接受作基线，"你好" = 6 UTF-8 字节
        transport.push(#"{"type":"task.output","session_id":"s1","agent_id":"sub-out","task_id":"task-o","offset":100,"text":"你好"}"#)
        #expect(await eventually(timeout: 1) { k5TaskOutputs(recorder).count == 1 })
        #expect(k5TaskOutputs(recorder)[0].offset == 100)
        #expect(k5TaskOutputs(recorder)[0].text == "你好")
        #expect(k5TaskOutputs(recorder)[0].contiguous)
        #expect(k5TaskOutputs(recorder)[0].agentID == "sub-out")

        // 连续块：100 + 6 = 106；"a🎉" = 1 + 4 = 5 字节 -> 下一块期望 111
        transport.push(#"{"type":"task.output","session_id":"s1","agent_id":"sub-out","task_id":"task-o","offset":106,"text":"a🎉"}"#)
        #expect(await eventually(timeout: 1) { k5TaskOutputs(recorder).count == 2 })
        #expect(k5TaskOutputs(recorder)[1].contiguous)

        // 跳号块：offset 120 != 111 -> contiguous=false，并把基线更新为 120+1=121
        transport.push(#"{"type":"task.output","session_id":"s1","agent_id":"sub-out","task_id":"task-o","offset":120,"text":"x"}"#)
        #expect(await eventually(timeout: 1) { k5TaskOutputs(recorder).count == 3 })
        #expect(k5TaskOutputs(recorder)[2].contiguous == false)

        transport.push(#"{"type":"task.output","session_id":"s1","agent_id":"sub-out","task_id":"task-o","offset":121,"text":"y"}"#)
        #expect(await eventually(timeout: 1) { k5TaskOutputs(recorder).count == 4 })
        #expect(k5TaskOutputs(recorder)[3].contiguous)

        // 专用 taskOutput case 唯一出口，不重复发 .frame(.taskOutput)
        let duplicateFrames = recorder.events.filter {
            if case .frame(.taskOutput) = $0 { return true }
            return false
        }
        #expect(duplicateFrames.isEmpty)

        // 断线重连：open 成功即自动对所有活跃 watch 重发 task.watch 并带 since_offset=122（不依赖 main ack）
        transport.fail(KimiWSError.receiveFailed("reconnect please"))
        #expect(await eventually(timeout: 1) { transport.openCount == 2 && k5ConnectedCount(recorder) == 2 })
        #expect(await eventually(timeout: 1) { k5Sent(transport, type: "task.watch").count >= 2 })
        let rewatch = try #require(k5Sent(transport, type: "task.watch").last)
        #expect(rewatch["session_id"] as? String == "s1")
        #expect(rewatch["agent_id"] as? String == "sub-out")
        #expect(rewatch["task_id"] as? String == "task-o")
        #expect(rewatch["since_offset"] as? Int == 122)

        // 订阅恢复：重连初始 main 订阅 ack 后 subscriptionAcknowledged 恢复 true
        _ = await eventually(timeout: 1) {
            k5Sent(transport, type: "subscribe").last?["session_id"] as? String == "s1"
                && k5Sent(transport, type: "subscribe").count >= 2
        }
        _ = k5AckLastSubscribe(transport, code: 0)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })

        // unwatch 清理偏移记录：重新 watch 不带 since_offset，首块重新作基线
        let watchCountBeforeReWatch = k5Sent(transport, type: "task.watch").count
        await client.unwatchTask(sessionID: "s1", agentID: "sub-out", taskID: "task-o")
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "task.unwatch").count == 1 }
        await client.watchTask(sessionID: "s1", agentID: "sub-out", taskID: "task-o")
        _ = await eventually(timeout: 1) { k5Sent(transport, type: "task.watch").count > watchCountBeforeReWatch }
        #expect(k5Sent(transport, type: "task.watch").last?["since_offset"] == nil)

        await client.stop()
        consumer.cancel()
    }

    @Test("握手 401 用 forceRefresh=true 刷新 token 并立即重试 open 一次成功发 .connected")
    func handshake401RefreshRetrySucceeds() async throws {
        let transport = FakeKimiTransport()
        transport.openErrors = [KimiWSError.handshakeFailed(status: 401, message: "expired")]
        let flagLog = K5ForceFlagLog()
        let provider: @Sendable (Bool) async throws -> String = { force in
            flagLog.append(force)
            return force ? "fresh-token" : "stale-token"
        }

        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: provider,
            clientID: "c",
            configuration: k5Config(reconnectBaseDelay: 5) // 若走普通退避 5s 内不会连上，证明是立即重试
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.start()

        #expect(await eventually(timeout: 1) { k5HasConnected(recorder) })
        #expect(transport.openCount == 2)
        #expect(transport.openCalls[0].headers["Authorization"] == "Bearer stale-token")
        #expect(transport.openCalls[1].headers["Authorization"] == "Bearer fresh-token")
        #expect(flagLog.snapshot == [false, true])
        #expect(k5ConnectedCount(recorder) == 1)
        #expect(!recorder.events.contains { if case .authFailed = $0 { return true }; return false })

        await client.stop()
        consumer.cancel()
    }

    @Test("握手 401 刷新后仍 401：发 .authFailed、停止疯狂重连、不 finish 事件流，上层再次 start 可恢复")
    func handshake401PersistentStopsHammering() async throws {
        let transport = FakeKimiTransport()
        transport.openError = KimiWSError.handshakeFailed(status: 401, message: "always denied")
        let flagLog = K5ForceFlagLog()
        let provider: @Sendable (Bool) async throws -> String = { force in
            flagLog.append(force)
            return "tok"
        }

        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: provider,
            clientID: "c",
            configuration: k5Config(reconnectBaseDelay: 0.02)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.start()

        #expect(await eventually(timeout: 1) {
            recorder.events.contains { if case .authFailed = $0 { return true }; return false }
        })
        #expect(transport.openCount == 2)
        #expect(flagLog.snapshot == [false, true])
        #expect(!k5HasConnected(recorder))
        #expect(!recorder.finished)
        #expect(await !client.statusSnapshot().opened)
        #expect(await !client.statusSnapshot().openRequested)

        try? await Task.sleep(for: .milliseconds(150))
        #expect(transport.openCount == 2, "authFailed 后不得继续每秒锤服务器")

        transport.openError = nil
        await client.start()
        #expect(await eventually(timeout: 1) { k5HasConnected(recorder) })
        #expect(transport.openCount == 3)

        await client.stop()
        consumer.cancel()
    }

    @Test("WS close 1008 鉴权关闭发 .authFailed 并停止重连；tokenProvider 未登录错误也发 authFailed 不 open")
    func authClose1008AndTokenFailure() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(reconnectBaseDelay: 0.02)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.start()
        #expect(await eventually(timeout: 1) { k5HasConnected(recorder) })

        transport.fail(KimiWSError.receiveFailed("WebSocket closed（code 1008）"))
        #expect(await eventually(timeout: 1) {
            recorder.events.contains { if case .authFailed = $0 { return true }; return false }
        })
        try? await Task.sleep(for: .milliseconds(120))
        #expect(transport.openCount == 1)
        #expect(!recorder.finished)
        await client.stop()
        consumer.cancel()

        let t2 = FakeKimiTransport()
        let c2 = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: t2,
            tokenProvider: { _ in throw KimiAuthError.notLoggedIn },
            configuration: k5Config()
        )
        let r2 = K5LiveEventRecorder()
        let cons2 = k5Collect(c2.events(), into: r2)
        await c2.start()
        #expect(await eventually(timeout: 1) {
            r2.events.contains { if case .authFailed = $0 { return true }; return false }
        })
        #expect(t2.openCount == 0)
        await c2.stop()
        cons2.cancel()
    }

    @Test("direct 401 不默认强刷云端 OAuth：header 仍是 directToken 并发 authFailed")
    func direct401NoOAuthRefresh() async throws {
        let transport = FakeKimiTransport()
        transport.openError = KimiWSError.handshakeFailed(status: 401, message: "bad direct token")
        let client = KimiLiveClient(
            endpoint: KimiServerEndpoint(origin: "http://127.0.0.1:8080", directToken: "static-lan-token"),
            transport: transport,
            tokenProvider: nil,
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.start()
        #expect(await eventually(timeout: 1) {
            recorder.events.contains { if case .authFailed = $0 { return true }; return false }
        })
        #expect(transport.openCount <= 2)
        #expect(transport.openCalls.allSatisfy { $0.headers["Authorization"] == "Bearer static-lan-token" })
        await client.stop()
        consumer.cancel()
    }

    @Test("多消费者广播各自收到完整事件；单个消费者退出不影响连接；stop 结束所有流")
    func multiConsumerBroadcastAndStop() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let r1 = K5LiveEventRecorder()
        let r2 = K5LiveEventRecorder()
        let s1 = client.events()
        let s2 = client.events()
        let c1 = k5Collect(s1, into: r1)
        let c2 = k5Collect(s2, into: r2)

        await client.setFocus("s1")
        await client.start()
        #expect(await eventually(timeout: 1) { k5HasConnected(r1) && k5HasConnected(r2) })

        transport.push(#"{"type":"context","session_id":"s1","context_tokens":1}"#)
        _ = await eventually(timeout: 1) {
            r1.events.contains { if case .frame(.context) = $0 { return true }; return false }
                && r2.events.contains { if case .frame(.context) = $0 { return true }; return false }
        }

        c1.cancel()
        _ = await c1.value
        transport.push(#"{"type":"context","session_id":"s1","context_tokens":2}"#)
        #expect(await eventually(timeout: 1) {
            r2.events.filter { if case .frame(.context) = $0 { return true }; return false }.count >= 2
        })
        #expect(await client.statusSnapshot().opened)
        #expect(transport.openCount == 1)

        await client.stop()
        #expect(await eventually(timeout: 1) { r2.finished && r1.finished })
        #expect(r2.error == nil)
        #expect(await !client.statusSnapshot().openRequested)
        #expect(await !client.statusSnapshot().opened)
        #expect(await !client.statusSnapshot().subscriptionAcknowledged)
        c2.cancel()
    }

    @Test("start 幂等不重复 open；stop 后重新 events + start 可重新连接")
    func startIdempotentAndRestartAfterStop() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let r1 = K5LiveEventRecorder()
        let cons1 = k5Collect(client.events(), into: r1)
        await client.setFocus("s1")
        await client.start()
        await client.start()
        #expect(await eventually(timeout: 1) { k5HasConnected(r1) })
        try? await Task.sleep(for: .milliseconds(40))
        #expect(transport.openCount == 1)
        #expect(k5ConnectedCount(r1) == 1)

        await client.stop()
        #expect(await eventually(timeout: 1) { r1.finished })

        let r2 = K5LiveEventRecorder()
        let cons2 = k5Collect(client.events(), into: r2)
        await client.start()
        #expect(await eventually(timeout: 1) { k5HasConnected(r2) })
        #expect(transport.openCount == 2)
        #expect(!k5Sent(transport, type: "subscribe").isEmpty)
        await client.stop()
        cons1.cancel()
        cons2.cancel()
    }

    @Test("断线退避期间 setFocus / stop 不被旧连接回调污染（generation 隔离）")
    func generationIsolationDuringBackoff() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(reconnectBaseDelay: 0.12, reconnectMaxDelay: 0.12)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s-old")
        await client.start()
        _ = await eventually(timeout: 1) { k5HasConnected(recorder) }

        let oldSessionSubsBeforeDrop = k5Sent(transport, type: "subscribe").filter {
            $0["session_id"] as? String == "s-old"
        }.count
        transport.fail(KimiWSError.receiveFailed("drop"))
        _ = await eventually(timeout: 1) {
            recorder.events.contains { if case .disconnected = $0 { return true }; return false }
        }
        // 退避 0.12s 期间切换 focus
        await client.setFocus("s-new")
        #expect(await eventually(timeout: 1) { transport.openCount == 2 })
        #expect(await eventually(timeout: 1) {
            k5Sent(transport, type: "subscribe").last?["session_id"] as? String == "s-new"
        })
        let oldSessionSubsAfterReconnect = k5Sent(transport, type: "subscribe").filter {
            $0["session_id"] as? String == "s-old"
        }.count
        #expect(oldSessionSubsAfterReconnect == oldSessionSubsBeforeDrop)

        // 再次断开后在退避期间 stop：不应再 open
        let opensBeforeStop = transport.openCount
        transport.finish()
        _ = await eventually(timeout: 1) {
            recorder.events.filter { if case .disconnected = $0 { return true }; return false }.count >= 2
        }
        await client.stop()
        try? await Task.sleep(for: .milliseconds(180))
        #expect(transport.openCount == opensBeforeStop)

        consumer.cancel()
    }

    @Test("业务帧广播 .frame 含 taskList/task/interaction 等，response 内部消化不重复广播 .frame(.response)")
    func businessFramesBroadcast() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config()
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        #expect(await eventually(timeout: 1) { k5HasConnected(recorder) })

        transport.push(#"{"type":"task.list","session_id":"s1","agent_id":"sub-q","tasks":[{"task_id":"t1","kind":"shell","status":"running"}]}"#)
        transport.push(#"{"type":"task","session_id":"s1","agent_id":"sub-q","task_id":"t2","status":"running"}"#)
        transport.push(#"{"type":"interaction","session_id":"s1","agent_id":"sub-q","interaction_id":"i-end","kind":"approval","status":"ended"}"#)
        transport.push(#"{"type":"response","request_id":"unmatched-r","code":0}"#)

        #expect(await eventually(timeout: 1) {
            recorder.events.filter { if case .frame = $0 { return true }; return false }.count >= 3
        })
        let frames = recorder.events.compactMap { event -> KimiInboundFrame? in
            if case let .frame(frame) = event { return frame }
            return nil
        }
        #expect(frames.contains { if case let .taskList(_, agent, tasks) = $0 { return agent == "sub-q" && tasks.first?.ownerAgentId == "sub-q" }; return false })
        #expect(frames.contains { if case let .task(_, _, task) = $0 { return task.taskId == "t2" && task.ownerAgentId == "sub-q" }; return false })
        #expect(frames.contains { if case let .interaction(i) = $0 { return i.interactionId == "i-end" && i.status == "ended" }; return false })
        #expect(!frames.contains { if case .response = $0 { return true }; return false })

        await client.stop()
        consumer.cancel()
    }

    @Test("临时订阅失败已排程的重试 task 在 setFocus 切换或 stop 时被取消，不会稍后补发旧 session 订阅")
    func scheduledSubscribeRetryCancelledOnFocusChangeAndStop() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5RelayEndpoint(),
            transport: transport,
            tokenProvider: k5TokenProvider(),
            clientID: "c",
            configuration: k5Config(subscribeRetryBaseDelay: 0.2)
        )
        let recorder = K5LiveEventRecorder()
        let consumer = k5Collect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        _ = await eventually(timeout: 1) { !k5Sent(transport, type: "subscribe").isEmpty }
        let req1 = try #require(k5LastRequestID(transport, type: "subscribe"))
        k5PushResponse(transport, requestID: req1, code: 50001, msg: "temp")
        _ = await eventually(timeout: 1) { await !client.statusSnapshot().subscriptionPending }

        // 重试计划在 0.2s 后触发，这里立即切到 s2（s1 的重试 task 必须被取消）
        await client.setFocus("s2")
        try? await Task.sleep(for: .milliseconds(300))
        let s1Subs = k5Sent(transport, type: "subscribe").filter { $0["session_id"] as? String == "s1" }
        #expect(s1Subs.count == 1, "旧 session 已取消的订阅重试不应再发出")
        #expect(k5Sent(transport, type: "subscribe").last?["session_id"] as? String == "s2")

        // 给 s2 制造一次临时失败排程重试，随后立即 stop：stop 后不应再发任何 subscribe
        let s2Req = try #require(k5LastRequestID(transport, type: "subscribe"))
        k5PushResponse(transport, requestID: s2Req, code: 50001, msg: "temp2")
        _ = await eventually(timeout: 1) { await !client.statusSnapshot().subscriptionPending }
        let totalSubsBeforeStop = k5Sent(transport, type: "subscribe").count
        await client.stop()
        try? await Task.sleep(for: .milliseconds(280))
        #expect(k5Sent(transport, type: "subscribe").count == totalSubsBeforeStop)

        consumer.cancel()
    }
}
