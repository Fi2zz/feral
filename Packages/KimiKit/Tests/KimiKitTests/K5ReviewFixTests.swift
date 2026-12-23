import Foundation
import Testing
@testable import KimiKit

// MARK: - Test Support Primitives (self-contained, private to this file)

private struct K5RTestTimeoutError: Error, CustomStringConvertible {
    var description: String { "K5R 测试等待超时" }
}

private final class K5RTimeoutRaceBox<T: Sendable>: @unchecked Sendable {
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

/// 超时即直接结算 continuation 的盒式竞速，不阻塞 `swift test` 进程。
private func k5rWithTimeout<T: Sendable>(
    _ seconds: TimeInterval = 1.0,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let box = K5RTimeoutRaceBox<T>()
    let worker = Task {
        do { box.complete(.success(try await operation())) }
        catch { box.complete(.failure(error)) }
    }
    box.setWorker(worker)
    let timer = Task {
        try? await Task.sleep(for: .seconds(seconds))
        box.complete(.failure(K5RTestTimeoutError()))
    }
    box.setTimer(timer)
    return try await box.wait()
}

private final class K5RMutex<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func get() -> T { lock.withLock { value } }

    @discardableResult
    func update<R>(_ body: (inout T) -> R) -> R { lock.withLock { body(&value) } }
}

private final class K5RWeakClientBox: @unchecked Sendable {
    weak var value: KimiLiveClient?
}

private final class K5RGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private var enteredCount = 0

    var entered: Bool { lock.withLock { enteredCount > 0 } }

    func wait() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                enteredCount += 1
                if isOpen { return true }
                continuations.append(cont)
                return false
            }
            if resumeNow { cont.resume() }
        }
    }

    func open() {
        let conts: [CheckedContinuation<Void, Never>] = lock.withLock {
            isOpen = true
            let all = continuations
            continuations = []
            return all
        }
        for cont in conts { cont.resume() }
    }
}

private final class K5RRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [KimiLiveEvent] = []
    private var finishedStorage = false

    var events: [KimiLiveEvent] { lock.withLock { storage } }
    var finished: Bool { lock.withLock { finishedStorage } }

    func append(_ event: KimiLiveEvent) {
        lock.withLock { storage.append(event) }
    }

    func markFinished() {
        lock.withLock { finishedStorage = true }
    }
}

private func k5rCollect(
    _ stream: AsyncThrowingStream<KimiLiveEvent, Error>,
    into recorder: K5RRecorder
) -> Task<Void, Never> {
    Task {
        do {
            for try await event in stream {
                recorder.append(event)
            }
        } catch {
            // 测试只关心事件与是否正常 finish
        }
        recorder.markFinished()
    }
}

private func k5rSent(_ transport: FakeKimiTransport, type: String) -> [[String: Any]] {
    transport.sentJSONObjects.filter { ($0["type"] as? String) == type }
}

private func k5rPushResponse(_ transport: FakeKimiTransport, requestID: String, code: Int, msg: String? = nil) {
    var object: [String: Any] = ["type": "response", "request_id": requestID, "code": code]
    if let msg { object["msg"] = msg }
    if let data = try? JSONSerialization.data(withJSONObject: object),
       let text = String(data: data, encoding: .utf8) {
        transport.push(text)
    }
}

private func k5rAckLastSubscribe(_ transport: FakeKimiTransport, code: Int = 0) -> String? {
    guard let id = k5rSent(transport, type: "subscribe").last?["request_id"] as? String else { return nil }
    k5rPushResponse(transport, requestID: id, code: code)
    return id
}

private func k5rConfig(
    staleThreshold: TimeInterval = 25,
    watchdogInterval: TimeInterval = 60,
    responseTimeout: TimeInterval = 1.0,
    reconnectBaseDelay: TimeInterval = 0.02,
    reconnectMaxDelay: TimeInterval = 0.2,
    subscribeRetryBaseDelay: TimeInterval = 0.05,
    subscribeRetryMaxDelay: TimeInterval = 4,
    subscribeRetryLongDelay: TimeInterval = 30
) -> KimiLiveConfiguration {
    KimiLiveConfiguration(
        staleThreshold: staleThreshold,
        watchdogInterval: watchdogInterval,
        responseTimeout: responseTimeout,
        reconnectBaseDelay: reconnectBaseDelay,
        reconnectMaxDelay: reconnectMaxDelay,
        reconnectJitterMax: 0,
        subscribeRetryBaseDelay: subscribeRetryBaseDelay,
        subscribeRetryMaxDelay: subscribeRetryMaxDelay,
        subscribeRetryLongDelay: subscribeRetryLongDelay
    )
}

private func k5rEndpoint() -> KimiServerEndpoint {
    KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "dev-1")
}

private func k5rToken() -> @Sendable (Bool) async throws -> String {
    { _ in "k5r-token" }
}

private func k5rConnectedCount(_ recorder: K5RRecorder) -> Int {
    recorder.events.filter { $0 == .connected }.count
}

private func k5rContextTokens(_ recorder: K5RRecorder) -> [Int] {
    recorder.events.compactMap { event in
        if case let .frame(.context(_, _, tokens, _)) = event { return tokens }
        return nil
    }
}

/// 按实际上行顺序模拟服务端维护 session -> agents 订阅集合。
private func k5rSimulatedServerSubscriptions(
    from objects: [[String: Any]]
) -> [String: Set<String>] {
    var sessions: [String: Set<String>] = [:]
    for object in objects {
        guard let type = object["type"] as? String,
              let sid = object["session_id"] as? String else { continue }
        switch type {
        case "subscribe":
            let agents = object["agent_ids"] as? [String] ?? ["main"]
            sessions[sid, default: []].formUnion(agents)
        case "unsubscribe":
            if let agents = object["agent_ids"] as? [String] {
                sessions[sid]?.subtract(agents)
            } else {
                sessions[sid] = nil
            }
        default:
            continue
        }
        if sessions[sid]?.isEmpty == true { sessions[sid] = nil }
    }
    return sessions
}

// MARK: - K5 Review Fix Tests

@Suite("K5 审查后修复：看门狗 / 上行串行化 / 订阅重试 / 生命周期")
struct K5ReviewFixTests {
    // MARK: Critical 1

    @Test("看门狗以当前连接活跃时刻为准：新连接 open 后无帧但未被旧 lastFrameAt 误杀，超阈值后才断开，stop 清理时间戳")
    func watchdogUsesCurrentConnectionReferenceNotOldLastFrame() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-wd",
            configuration: k5rConfig(
                staleThreshold: 25,
                watchdogInterval: 60,
                reconnectBaseDelay: 0.15,
                reconnectMaxDelay: 0.15
            )
        )
        let recorder = K5RRecorder()
        let consumer = k5rCollect(client.events(), into: recorder)
        await client.start()
        #expect(await eventually(timeout: 1.5) { k5rConnectedCount(recorder) == 1 })

        transport.push(#"{"type":"ping"}"#)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().lastFrameAt != nil })
        let frameAt1 = try #require(await client.statusSnapshot().lastFrameAt)

        // 连接 #1 静默超阈值触发看门狗 -> 退避 >= 0.15s -> 连接 #2 open（不推任何帧）
        await client.checkWatchdog(now: frameAt1.addingTimeInterval(26))
        #expect(await eventually(timeout: 2) { transport.openCount >= 2 && k5rConnectedCount(recorder) >= 2 })

        // 距旧 lastFrameAt 已 25.05s（>25s），但由于中间退避 sleep 保证 >= 0.15s，
        // 距本次连接 connectedAt 最多只有 25.05 - 0.15 = 24.90s（<25s）。
        let nowEarly = frameAt1.addingTimeInterval(25.05)
        await client.checkWatchdog(now: nowEarly)
        try? await Task.sleep(for: .milliseconds(80))

        #expect(transport.openCount == 2, "新连接刚 open 不到阈值，绝不能被旧 lastFrameAt 看门狗杀掉")
        #expect(k5rConnectedCount(recorder) == 2)
        #expect(await client.statusSnapshot().opened)
        #expect(recorder.events.filter {
            if case .disconnected = $0 { return true }
            return false
        }.count == 1)

        // 距当前连接 connectedAt 真超过阈值后仍正常触发看门狗
        await client.checkWatchdog(now: Date().addingTimeInterval(26))
        #expect(await eventually(timeout: 2) { transport.openCount >= 3 && k5rConnectedCount(recorder) >= 3 })

        // stop 清理时间戳状态；stop 后重新 events() + start() 不被旧时间戳误杀
        await client.stop()
        #expect(await client.statusSnapshot().lastFrameAt == nil)
        #expect(await eventually(timeout: 1) { recorder.finished })

        let recorder2 = K5RRecorder()
        let consumer2 = k5rCollect(client.events(), into: recorder2)
        await client.start()
        #expect(await eventually(timeout: 1.5) { k5rConnectedCount(recorder2) == 1 })
        let openAfterRestart = transport.openCount
        await client.checkWatchdog(now: Date())
        try? await Task.sleep(for: .milliseconds(50))
        #expect(transport.openCount == openAfterRestart)
        #expect(await client.statusSnapshot().opened)

        await client.stop()
        consumer.cancel()
        consumer2.cancel()
    }

    // MARK: Important 1

    @Test("并发 setFocus 交错（首个 send 卡 gate）：上行严格按序，subscribe(B) 不落 subscribe(C) 之后，服务端只剩 C")
    func concurrentSetFocusDoesNotSendStaleSubscribeAfterLatest() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-focus",
            configuration: k5rConfig()
        )
        await client.setFocus("sA")
        await client.start()
        #expect(await eventually(timeout: 1) { !k5rSent(transport, type: "subscribe").isEmpty })
        _ = k5rAckLastSubscribe(transport)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })

        let gate = K5RGate()
        let sendCalls = K5RMutex(0)
        transport.onSend = { _ in
            let index = sendCalls.update { value -> Int in
                value += 1
                return value
            }
            if index == 1 { await gate.wait() }
        }

        let taskB = Task { await client.setFocus("sB") }
        #expect(await eventually(timeout: 1) { gate.entered }, "Task1 的 unsubscribe(A) 应卡在首个 send gate 上")

        await client.setFocus("sC")
        // 给旧实现足够时间把 subscribe(C) 发到 transport（它不被第 2 个 send gate 拦截）
        try? await Task.sleep(for: .milliseconds(40))
        gate.open()
        _ = try await k5rWithTimeout(1) { await taskB.value }
        try? await Task.sleep(for: .milliseconds(80))

        let objects = transport.sentJSONObjects
        let subBIndices = objects.indices.filter {
            (objects[$0]["type"] as? String) == "subscribe" && (objects[$0]["session_id"] as? String) == "sB"
        }
        let subCIndices = objects.indices.filter {
            (objects[$0]["type"] as? String) == "subscribe" && (objects[$0]["session_id"] as? String) == "sC"
        }
        let subBAfterSubC = subBIndices.contains { bIdx in
            subCIndices.contains { cIdx in bIdx > cIdx }
        }
        #expect(!subCIndices.isEmpty)
        #expect(!subBAfterSubC, "过期 subscribe(B) 绝不能落在 subscribe(C) 之后；实际上行：\(objects)")

        let serverSessions = k5rSimulatedServerSubscriptions(from: objects)
        #expect(serverSessions.keys.sorted() == ["sC"], "服务端最终订阅 session 集合应为 {sC}，实际 \(serverSessions)")

        await client.stop()
    }

    @Test("addAgents 与 removeAgents 交错：上行串行后 unsubscribe 不早于 subscribe，服务端不残留 a1")
    func addRemoveAgentsInterleavingLeavesNoServerResidue() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-agents",
            configuration: k5rConfig()
        )
        await client.setFocus("s1")
        await client.start()
        #expect(await eventually(timeout: 1) { !k5rSent(transport, type: "subscribe").isEmpty })
        _ = k5rAckLastSubscribe(transport)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })

        let gate = K5RGate()
        let sendCalls = K5RMutex(0)
        transport.onSend = { _ in
            let index = sendCalls.update { value -> Int in
                value += 1
                return value
            }
            if index == 1 { await gate.wait() }
        }

        let addTask = Task { await client.addAgents(["a1"]) }
        #expect(await eventually(timeout: 1) { gate.entered })
        await client.removeAgents(["a1"])
        try? await Task.sleep(for: .milliseconds(30))
        gate.open()
        _ = try await k5rWithTimeout(1) { await addTask.value }
        try? await Task.sleep(for: .milliseconds(80))

        let objects = transport.sentJSONObjects
        let server = k5rSimulatedServerSubscriptions(from: objects)
        #expect(!(server["s1"] ?? []).contains("a1"), "服务端不应残留已移除的 a1；上行：\(objects)")

        await client.stop()
    }

    @Test("watchTask 与 unwatchTask 交错：上行串行保证 watch 先于 unwatch，服务端最终未 watch")
    func watchUnwatchInterleavingEndsUnwatched() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-watch-order",
            configuration: k5rConfig()
        )
        await client.start()
        // 等 transport open 完成进入 opened 状态
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().opened })

        let gate = K5RGate()
        let sendCalls = K5RMutex(0)
        transport.onSend = { _ in
            let index = sendCalls.update { value -> Int in
                value += 1
                return value
            }
            if index == 1 { await gate.wait() }
        }

        let watchTaskHandle = Task {
            await client.watchTask(sessionID: "s1", agentID: "a1", taskID: "t1")
        }
        #expect(await eventually(timeout: 1) { gate.entered })
        await client.unwatchTask(sessionID: "s1", agentID: "a1", taskID: "t1")
        try? await Task.sleep(for: .milliseconds(30))
        gate.open()
        _ = try await k5rWithTimeout(1) { await watchTaskHandle.value }
        try? await Task.sleep(for: .milliseconds(80))

        let objects = transport.sentJSONObjects
        let watchIndices = objects.indices.filter { (objects[$0]["type"] as? String) == "task.watch" }
        let unwatchIndices = objects.indices.filter { (objects[$0]["type"] as? String) == "task.unwatch" }
        #expect(!watchIndices.isEmpty && !unwatchIndices.isEmpty)
        if let lastWatch = watchIndices.last, let firstUnwatch = unwatchIndices.first {
            #expect(lastWatch < firstUnwatch, "task.watch 必须先于 task.unwatch 到达服务端，实际上行 \(objects)")
        }

        await client.stop()
    }

    // MARK: Important 2

    @Test("main 50001 后排 retry，窗口内增量也 50001：retry 全量重发缺口，ack 含 main 即 subscriptionAcknowledged=true")
    func mainAndIncrementalFailureShareRetryWithoutLosingMainAck() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-retry-merge",
            configuration: k5rConfig(subscribeRetryBaseDelay: 0.25)
        )
        let recorder = K5RRecorder()
        let consumer = k5rCollect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        #expect(await eventually(timeout: 1) { !k5rSent(transport, type: "subscribe").isEmpty })
        let firstID = try #require(k5rSent(transport, type: "subscribe").last?["request_id"] as? String)

        let t0 = Date()
        k5rPushResponse(transport, requestID: firstID, code: 50001, msg: "temp")
        #expect(await eventually(timeout: 1) { await !client.statusSnapshot().subscriptionPending })

        await client.addAgents(["a1"])
        #expect(await eventually(timeout: 1) {
            k5rSent(transport, type: "subscribe").contains { ($0["agent_ids"] as? [String]) == ["a1"] }
        })
        let incID = try #require(
            k5rSent(transport, type: "subscribe").last(where: { ($0["agent_ids"] as? [String]) == ["a1"] })?["request_id"] as? String
        )
        k5rPushResponse(transport, requestID: incID, code: 50001, msg: "temp-inc")
        #expect(await eventually(timeout: 1) { await !client.statusSnapshot().subscriptionPending })
        #expect(Date().timeIntervalSince(t0) < 0.2, "准备工作应在 0.25s 首个 retry timer 触发前完成")

        #expect(await eventually(timeout: 2) { k5rSent(transport, type: "subscribe").count >= 3 })
        let retrySub = try #require(k5rSent(transport, type: "subscribe").last)
        #expect(Set(retrySub["agent_ids"] as? [String] ?? []) == Set(["main", "a1"]))
        let retryID = try #require(retrySub["request_id"] as? String)
        k5rPushResponse(transport, requestID: retryID, code: 0)

        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })
        #expect(recorder.events.contains(.subscriptionAcknowledged(sessionID: "s1")))

        // ack 后无残留双 timer 重发
        let countAfterAck = k5rSent(transport, type: "subscribe").count
        try? await Task.sleep(for: .milliseconds(350))
        #expect(k5rSent(transport, type: "subscribe").count == countAfterAck)

        await client.stop()
        consumer.cancel()
    }

    @Test("连续临时失败退避单调增长不被后续 0 次批次拉回 base，已有 timer 不取消重排不产生双 timer")
    func subscribeRetryBackoffMonotonicAndSingleTimerPerSession() async throws {
        let transport = FakeKimiTransport()
        let sendTimes = K5RMutex<[Date]>([])
        transport.onSend = { _ in
            sendTimes.update { $0.append(Date()) }
        }
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-backoff",
            configuration: k5rConfig(
                responseTimeout: 1.0,
                subscribeRetryBaseDelay: 0.1,
                subscribeRetryMaxDelay: 4,
                subscribeRetryLongDelay: 30
            )
        )
        await client.setFocus("s1")
        await client.start()

        // 第 1 次 main subscribe 50001 -> 第 1 次 retry（0.1s 后）
        #expect(await eventually(timeout: 1) { k5rSent(transport, type: "subscribe").count == 1 })
        let id1 = try #require(k5rSent(transport, type: "subscribe")[0]["request_id"] as? String)
        k5rPushResponse(transport, requestID: id1, code: 50001)
        #expect(await eventually(timeout: 1.5) { k5rSent(transport, type: "subscribe").count == 2 })
        let t2 = sendTimes.get()[1]

        // 第 1 次 retry 50001 -> 排第 2 次 retry（attempts=2，应 0.2s 后，而非 0.1s）
        let id2 = try #require(k5rSent(transport, type: "subscribe")[1]["request_id"] as? String)
        k5rPushResponse(transport, requestID: id2, code: 50001)
        #expect(await eventually(timeout: 1) { await !client.statusSnapshot().subscriptionPending })

        // 第 2 次 retry timer 未触发时又发增量 a1 并立即 50001：不应取消/重排已有 timer，也不应另开并行 timer
        await client.addAgents(["a1"])
        #expect(await eventually(timeout: 1) { k5rSent(transport, type: "subscribe").count == 3 })
        let id3 = try #require(k5rSent(transport, type: "subscribe")[2]["request_id"] as? String)
        k5rPushResponse(transport, requestID: id3, code: 50001)

        #expect(await eventually(timeout: 2) { k5rSent(transport, type: "subscribe").count >= 4 })
        let allTimes = sendTimes.get()
        #expect(allTimes.count >= 4)
        let gapAfterRetry1 = allTimes[3].timeIntervalSince(t2)
        #expect(gapAfterRetry1 >= 0.19, "第 2 次 retry 间隔应约 0.2s（指数退避增长且不被增量 50001 拉回 0.1s），实测 \(gapAfterRetry1)")

        let retry2 = k5rSent(transport, type: "subscribe")[3]
        #expect(Set(retry2["agent_ids"] as? [String] ?? []) == Set(["main", "a1"]))
        _ = k5rAckLastSubscribe(transport, code: 0)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })

        // 确认只有一个 timer 触发（总共恰好 4 次 subscribe，成功 ack 后不再多发）
        let finalCount = k5rSent(transport, type: "subscribe").count
        #expect(finalCount == 4)
        try? await Task.sleep(for: .milliseconds(350))
        #expect(k5rSent(transport, type: "subscribe").count == finalCount)

        await client.stop()
    }

    // MARK: Important 3

    @Test("stop 卡在 transport.close 时：事件流已同步 finish；start 新流与新 socket 不被迟到的旧 stop 关闭")
    func stopDuringSlowCloseDoesNotClobberNewStart() async throws {
        let transport = FakeKimiTransport()
        let closeGate = K5RGate()
        let closeCalls = K5RMutex(0)
        transport.onClose = {
            let index = closeCalls.update { value -> Int in
                value += 1
                return value
            }
            if index == 1 { await closeGate.wait() }
        }

        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-stop-race",
            configuration: k5rConfig(reconnectBaseDelay: 0.02)
        )
        let recorder1 = K5RRecorder()
        let consumer1 = k5rCollect(client.events(), into: recorder1)
        await client.setFocus("s1")
        await client.start()
        #expect(await eventually(timeout: 1) { k5rConnectedCount(recorder1) == 1 })

        let stopTask = Task { await client.stop() }
        #expect(await eventually(timeout: 1) { closeGate.entered })
        // close 仍卡在 gate 上，但 stop 的状态清理与 eventHub.finishAll 必须已经同步完成
        #expect(await eventually(timeout: 1) { recorder1.finished }, "stop 应在 await close 之前 finish 旧事件流")
        #expect(await !client.statusSnapshot().openRequested)

        // close 还没返回时启动新会话并注册新流
        let recorder2 = K5RRecorder()
        let stream2 = client.events()
        let consumer2 = k5rCollect(stream2, into: recorder2)
        await client.start()
        #expect(await eventually(timeout: 1.5) { k5rConnectedCount(recorder2) == 1 }, "旧 close 挂起不应阻塞新 open 完成并发 .connected")

        transport.push(#"{"type":"context","session_id":"s1","context_tokens":7}"#)
        #expect(await eventually(timeout: 1) { k5rContextTokens(recorder2).contains(7) })

        // 放行旧 close，让旧 stop() 完成
        closeGate.open()
        try await k5rWithTimeout(1) { await stopTask.value }

        // 旧 stop 完成后，新流绝不能被 finish，新 socket 继续可用
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!recorder2.finished, "新 start() 创建的 events() 流绝不能被旧 stop() 迟到 finish")
        transport.push(#"{"type":"context","session_id":"s1","context_tokens":8}"#)
        #expect(await eventually(timeout: 1) { k5rContextTokens(recorder2).contains(8) })
        #expect(await client.statusSnapshot().opened)
        #expect(transport.openCount == 2)

        await client.stop()
        consumer1.cancel()
        consumer2.cancel()
    }

    // MARK: Important 4

    @Test("subscribe 的 transport.send 首次抛错后自动按退避重试并恢复 ack，重试间隔 subscriptionPending=false")
    func subscribeSendFailureAutomaticallyRetries() async throws {
        let transport = FakeKimiTransport()
        let subscribeSendAttempts = K5RMutex(0)
        transport.onSend = { text in
            guard let data = text.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  obj["type"] as? String == "subscribe" else { return }
            let attempt = subscribeSendAttempts.update { value -> Int in
                value += 1
                return value
            }
            if attempt == 1 { throw KimiWSError.notOpen }
        }

        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-send-retry",
            configuration: k5rConfig(
                responseTimeout: 1.0,
                subscribeRetryBaseDelay: 0.2
            )
        )
        let recorder = K5RRecorder()
        let consumer = k5rCollect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()

        // 第一次 send 抛错后未送达 socket（sent 里还没有 subscribe），退避间隔期间 subscriptionPending 为 false
        #expect(await eventually(timeout: 1) { subscribeSendAttempts.get() >= 1 })
        #expect(await eventually(timeout: 1) { await !client.statusSnapshot().subscriptionPending })

        // 无人外部干预，等待自动重试把第二次 subscribe 发出去
        #expect(await eventually(timeout: 1.5) { !k5rSent(transport, type: "subscribe").isEmpty },
                "subscribe send 抛错后必须自动重试，不能静默漏订")
        let retry = try #require(k5rSent(transport, type: "subscribe").last)
        #expect(retry["agent_ids"] as? [String] == ["main"])
        _ = k5rAckLastSubscribe(transport, code: 0)
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().subscriptionAcknowledged })
        #expect(recorder.events.contains(.subscriptionAcknowledged(sessionID: "s1")))
        #expect(subscribeSendAttempts.get() >= 2)

        await client.stop()
        consumer.cancel()
    }

    @Test("串行上行队列中 task.stop 的 send 抛错精确抛回对应 continuation，不被 try? 吞掉或卡死")
    func queuedStopTaskSendErrorPropagatesToCaller() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-stop-err",
            configuration: k5rConfig(responseTimeout: 2.0)
        )
        await client.start()
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().opened })

        let gate = K5RGate()
        let sendCalls = K5RMutex(0)
        let stopSendStarted = K5RMutex(false)
        transport.onSend = { text in
            let index = sendCalls.update { value -> Int in
                value += 1
                return value
            }
            if index == 1 {
                await gate.wait()
                return
            }
            if let data = text.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               obj["type"] as? String == "task.stop" {
                stopSendStarted.update { $0 = true }
                throw KimiWSError.notOpen
            }
        }

        // 用 addAgents 需要一个 focus；直接用一个会发上行帧的前置操作触发第一次 send 卡 gate
        // 这里用 watchTask（无需 focus）让首个 send 卡住，随后排队的 task.stop 必须等前一个 send 结束后才发送。
        let firstOp = Task { await client.watchTask(sessionID: "s1", agentID: "a1", taskID: "t-block") }
        #expect(await eventually(timeout: 1) { gate.entered })

        let stopResult = Task { () -> Result<Void, any Error> in
            do {
                try await client.stopTask(sessionID: "s1", agentID: "a1", taskID: "t-stop")
                return .success(())
            } catch {
                return .failure(error)
            }
        }

        // 前一个 send 还卡在 gate 时，task.stop 不应绕过它并发上 socket
        try? await Task.sleep(for: .milliseconds(40))
        #expect(!stopSendStarted.get(), "上行必须串行：前一个 send 未完成前 task.stop 不应进入 transport.send")
        #expect(transport.sentJSONObjects.isEmpty)

        gate.open()
        _ = try await k5rWithTimeout(1) { await firstOp.value }
        let result = try await k5rWithTimeout(1) { await stopResult.value }
        if case let .failure(error) = result {
            #expect((error as? KimiWSError) == .notOpen)
        } else {
            Issue.record("task.stop 的 send 抛错应原样抛回调用方")
        }

        await client.stop()
    }

    // MARK: Minor 1

    @Test("watch 在 open 即恢复（不依赖 main subscribe ack），session subscribe 持续 50001 也能恢复 watch 输出")
    func watchesRestoreOnOpenEvenWhenSubscribeKeepsFailing() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-watch-open",
            configuration: k5rConfig(
                reconnectBaseDelay: 0.02,
                subscribeRetryBaseDelay: 0.05
            )
        )
        let recorder = K5RRecorder()
        let consumer = k5rCollect(client.events(), into: recorder)
        await client.setFocus("s1")
        await client.start()
        #expect(await eventually(timeout: 1) { !k5rSent(transport, type: "subscribe").isEmpty })

        await client.watchTask(sessionID: "s1", agentID: "sub-1", taskID: "w1")
        #expect(await eventually(timeout: 1) { k5rSent(transport, type: "task.watch").count == 1 })

        transport.push(#"{"type":"task.output","session_id":"s1","agent_id":"sub-1","task_id":"w1","offset":10,"text":"ab"}"#)
        #expect(await eventually(timeout: 1) {
            recorder.events.contains { if case .taskOutput = $0 { return true }; return false }
        })

        transport.fail(KimiWSError.receiveFailed("drop for watch restore"))
        #expect(await eventually(timeout: 1.5) { transport.openCount >= 2 && k5rConnectedCount(recorder) >= 2 })

        // 不给任何 subscribe ack，仅 open 成功就应恢复 watch 且带 since_offset=12（10 + "ab".utf8.count）
        #expect(await eventually(timeout: 1) { k5rSent(transport, type: "task.watch").count >= 2 },
                "重连 open 成功即应恢复 watch，不能等 main subscribe ack")
        let rewatch = try #require(k5rSent(transport, type: "task.watch").last)
        #expect(rewatch["session_id"] as? String == "s1")
        #expect(rewatch["agent_id"] as? String == "sub-1")
        #expect(rewatch["task_id"] as? String == "w1")
        #expect(rewatch["since_offset"] as? Int == 12)

        // 持续让所有 subscribe 返回 50001（临时失败），watch 依然能收输出
        let repliedIDs = K5RMutex<Set<String>>([])
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(20))
            for sub in k5rSent(transport, type: "subscribe") {
                if let id = sub["request_id"] as? String {
                    let shouldReply = repliedIDs.update { ids -> Bool in
                        if ids.contains(id) { return false }
                        ids.insert(id)
                        return true
                    }
                    if shouldReply { k5rPushResponse(transport, requestID: id, code: 50001) }
                }
            }
        }
        #expect(await !client.statusSnapshot().subscriptionAcknowledged)

        let beforeOutputs = recorder.events.filter { if case .taskOutput = $0 { return true }; return false }.count
        transport.push(#"{"type":"task.output","session_id":"s1","agent_id":"sub-1","task_id":"w1","offset":12,"text":"cd"}"#)
        #expect(await eventually(timeout: 1) {
            recorder.events.filter { if case .taskOutput = $0 { return true }; return false }.count > beforeOutputs
        })

        await client.stop()
        consumer.cancel()
    }

    @Test("重复 watchTask 同一 key 幂等不重发；unwatch 后迟到的 task.output 不再 emit")
    func duplicateWatchIdempotentAndUnwatchedOutputIgnored() async throws {
        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-watch-idem",
            configuration: k5rConfig()
        )
        let recorder = K5RRecorder()
        let consumer = k5rCollect(client.events(), into: recorder)
        await client.start()
        #expect(await eventually(timeout: 1) { await client.statusSnapshot().opened })

        await client.watchTask(sessionID: "s1", agentID: "a1", taskID: "t1")
        #expect(await eventually(timeout: 1) { k5rSent(transport, type: "task.watch").count == 1 })

        await client.watchTask(sessionID: "s1", agentID: "a1", taskID: "t1")
        await client.watchTask(sessionID: "s1", agentID: "a1", taskID: "t1")
        try? await Task.sleep(for: .milliseconds(60))
        #expect(k5rSent(transport, type: "task.watch").count == 1, "同一活跃 watch key 重复 watchTask 应幂等不重复发帧")

        transport.push(#"{"type":"task.output","session_id":"s1","agent_id":"a1","task_id":"t1","offset":0,"text":"abc"}"#)
        #expect(await eventually(timeout: 1) {
            recorder.events.contains { if case .taskOutput = $0 { return true }; return false }
        })

        await client.unwatchTask(sessionID: "s1", agentID: "a1", taskID: "t1")
        #expect(await eventually(timeout: 1) { k5rSent(transport, type: "task.unwatch").count == 1 })

        transport.push(#"{"type":"task.output","session_id":"s1","agent_id":"a1","task_id":"t1","offset":3,"text":"late"}"#)
        try? await Task.sleep(for: .milliseconds(60))
        let outputs = recorder.events.filter { if case .taskOutput = $0 { return true }; return false }
        #expect(outputs.count == 1, "unwatch 后迟到的 task.output 不应再 emit")

        await client.stop()
        consumer.cancel()
    }

    // MARK: Minor 2

    @Test("isAuthCloseFailure 不误判含 11008 的网络错误为 1008 鉴权失败；仍正常自动重连")
    func authCloseDoesNotMisfireOn11008AndStillReconnects() async throws {
        for message in ["网络错误：连接端口 11008 中断", "WebSocket closed（code 11008）"] {
            let transport = FakeKimiTransport()
            let client = KimiLiveClient(
                endpoint: k5rEndpoint(),
                transport: transport,
                tokenProvider: k5rToken(),
                clientID: "k5r-11008",
                configuration: k5rConfig(reconnectBaseDelay: 0.02)
            )
            let recorder = K5RRecorder()
            let consumer = k5rCollect(client.events(), into: recorder)
            await client.start()
            #expect(await eventually(timeout: 1) { k5rConnectedCount(recorder) == 1 })

            transport.fail(KimiWSError.receiveFailed(message))
            #expect(await eventually(timeout: 1.5) { transport.openCount >= 2 && k5rConnectedCount(recorder) >= 2 },
                    "含 11008 的普通网络断线应自动重连：\(message)")
            #expect(!recorder.events.contains { if case .authFailed = $0 { return true }; return false })

            await client.stop()
            consumer.cancel()
        }
    }

    // MARK: Minor 3

    @Test("KimiFrameDecoder：response 缺 code 默认 -1 不当成功 0，client 收到缺 code 响应走失败分支不误置 ack")
    func responseMissingCodeDefaultsToMinusOne() async throws {
        let decoded = KimiFrameDecoder.decode(#"{"type":"response","request_id":"r-no-code","msg":"weird"}"#)
        guard case let .response(requestID, code, _, _) = decoded else {
            Issue.record("应解码为 response")
            return
        }
        #expect(requestID == "r-no-code")
        #expect(code == -1)

        let transport = FakeKimiTransport()
        let client = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-no-code",
            configuration: k5rConfig(subscribeRetryBaseDelay: 0.05)
        )
        await client.setFocus("s1")
        await client.start()
        #expect(await eventually(timeout: 1) { !k5rSent(transport, type: "subscribe").isEmpty })
        let reqID = try #require(k5rSent(transport, type: "subscribe").last?["request_id"] as? String)

        transport.push(#"{"type":"response","request_id":"\#(reqID)","msg":"missing code"}"#)
        // 缺 code 应走非 0 失败分支并自动重试第二次 subscribe，而不是误判 ack 成功
        #expect(await eventually(timeout: 1) { k5rSent(transport, type: "subscribe").count >= 2 })
        #expect(await !client.statusSnapshot().subscriptionAcknowledged)

        await client.stop()
    }

    // MARK: Minor 4 guard

    @Test("释放 KimiLiveClient（未显式 stop）不发生永久自保持，deinit 兜底取消任务")
    func clientDeallocatesWhenReleasedWithoutStop() async throws {
        let transport = FakeKimiTransport()
        var client: KimiLiveClient? = KimiLiveClient(
            endpoint: k5rEndpoint(),
            transport: transport,
            tokenProvider: k5rToken(),
            clientID: "k5r-deinit",
            configuration: k5rConfig()
        )
        let weakBox = K5RWeakClientBox()
        weakBox.value = client
        await client?.start()
        #expect(await eventually(timeout: 1) { transport.openCount == 1 })
        client = nil
        #expect(await eventually(timeout: 1) { weakBox.value == nil }, "client 释放后不应因内部 Task 强引用环而泄漏")
    }
}
