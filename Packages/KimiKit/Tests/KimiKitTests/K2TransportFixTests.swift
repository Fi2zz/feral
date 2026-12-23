import Foundation
import Testing
@testable import KimiKit

#if os(macOS)
private struct K2TimeoutError: Error, CustomStringConvertible {
    var description: String { "K2 test timed out waiting for async operation" }
}

private final class TimeoutRaceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var worker: Task<Void, Never>?
    private var completed = false

    init(continuation: CheckedContinuation<T, any Error>) {
        self.continuation = continuation
    }

    func setWorker(_ task: Task<Void, Never>) {
        let cancelNow: Bool = lock.withLock {
            if completed { return true }
            worker = task
            return false
        }
        if cancelNow { task.cancel() }
    }

    func complete(with result: Result<T, any Error>, cancelWorker: Bool) {
        let pair: (CheckedContinuation<T, any Error>?, Task<Void, Never>?)? = lock.withLock {
            guard !completed else { return nil }
            completed = true
            let cont = continuation
            continuation = nil
            let task = worker
            worker = nil
            return (cont, task)
        }
        guard let pair else { return }
        if cancelWorker { pair.1?.cancel() }
        pair.0?.resume(with: result)
    }
}

/// 带超时的 task group 包装；内部用非结构化 worker + 一次性 continuation 桥接，
/// 即使被测代码泄漏 continuation 永久不 resume，也能在 `seconds` 秒内返回超时错误而不卡死测试进程。
private func withK2Timeout<T: Sendable>(
    _ seconds: TimeInterval,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let bridged = Task {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, any Error>) in
            let box = TimeoutRaceBox<T>(continuation: cont)
            let worker = Task {
                do { box.complete(with: .success(try await operation()), cancelWorker: false) }
                catch { box.complete(with: .failure(error), cancelWorker: false) }
            }
            box.setWorker(worker)
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                box.complete(with: .failure(K2TimeoutError()), cancelWorker: true)
            }
        }
    }
    return try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await bridged.value }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64((seconds + 0.2) * 1_000_000_000))
            throw K2TimeoutError()
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw K2TimeoutError() }
        return value
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite("K2 Transport 修复（Critical 1 / Important 3）")
struct K2TransportFixTests {
    // MARK: - Critical 1: uploadProgress 取消竞态

    @Test("预取消 Task 调用带 uploadProgress 的 perform：0.5s 内抛 CancellationError 且不发起网络请求")
    func uploadProgressPreCancelledNeverHangs() async throws {
        let received = AtomicCounter()
        let countedServer = try LoopbackTCPServer { _, connection in
            received.increment()
            connection.sendHTTP(.json("{\"ok\":true}"))
        }
        defer { countedServer.stop() }

        let transport = URLSessionKimiHTTPTransport()
        let url = URL(string: countedServer.httpBase + "/upload")!

        for _ in 0..<10 {
            let outcome: Result<KimiHTTPResponse, any Error>
            do {
                outcome = try await withK2Timeout(0.5) {
                    await withTaskGroup(of: Result<KimiHTTPResponse, any Error>.self) { group in
                        group.cancelAll()
                        group.addTask {
                            do {
                                let resp = try await transport.perform(KimiHTTPRequest(
                                    url: url,
                                    method: "POST",
                                    headers: ["Content-Type": "application/octet-stream"],
                                    body: Data(repeating: 0x41, count: 16 * 1024),
                                    uploadProgress: { _, _ in }
                                ))
                                return .success(resp)
                            } catch {
                                return .failure(error)
                            }
                        }
                        let first = await group.next()
                        group.cancelAll()
                        return first ?? .failure(CancellationError())
                    }
                }
            } catch is K2TimeoutError {
                Issue.record("预取消带 uploadProgress 的 perform 在 0.5s 内未返回（continuation 泄漏永久挂起）")
                return
            }

            switch outcome {
            case .success(let response):
                Issue.record("预取消的 perform 不应成功返回 HTTP \(response.statusCode)")
                return
            case .failure(let error):
                #expect(error is CancellationError, "预取消应抛 CancellationError，实际得到 \(type(of: error)): \(error)")
            }
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(received.value == 0, "预取消 Task 不应调用 task.resume() 发起网络传输，实际收到 \(received.value) 个请求")
    }

    @Test("在途带 uploadProgress 的 perform 被取消后 1s 内抛 CancellationError 并释放会话")
    func uploadProgressInFlightCancelThrowsPromptly() async throws {
        let arrived = AtomicCounter()
        let server = try LoopbackTCPServer { _, connection in
            arrived.increment()
            // 保持连接直到客户端取消断开（最多 3s 兜底）
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline, !connection.isClosed {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        defer { server.stop() }

        let transport = URLSessionKimiHTTPTransport()
        let url = URL(string: server.httpBase + "/slow-upload")!

        for _ in 0..<5 {
            let before = arrived.value
            let task = Task {
                try await transport.perform(KimiHTTPRequest(
                    url: url,
                    method: "POST",
                    body: Data(repeating: 0x42, count: 32 * 1024),
                    uploadProgress: { _, _ in }
                ))
            }
            // 等服务端收到请求再取消，确保取消发生在请求在途期间
            let waitDeadline = Date().addingTimeInterval(0.3)
            while arrived.value == before, Date() < waitDeadline {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            task.cancel()
            do {
                let resp = try await withK2Timeout(1.0) { try await task.value }
                Issue.record("在途取消的 perform 不应成功返回 HTTP \(resp.statusCode)")
            } catch is CancellationError {
                // expected
            } catch is K2TimeoutError {
                Issue.record("在途取消后 perform 在 1s 内未返回（挂起）")
            } catch {
                Issue.record("在途取消期望 CancellationError，实际得到 \(error)")
            }
        }
    }

    @Test("uploadProgress 取消与完成并发竞争 30 轮：不挂起、不多重 resume 崩溃")
    func uploadProgressConcurrentCancelCompletionRace() async throws {
        let server = try LoopbackTCPServer { _, connection in
            // 极短延迟制造 cancel 与 didComplete 并发交错窗口
            Thread.sleep(forTimeInterval: 0.002)
            connection.sendHTTP(.json("{\"ok\":true}"))
        }
        defer { server.stop() }
        let url = URL(string: server.httpBase + "/race")!
        let transport = URLSessionKimiHTTPTransport()

        for round in 0..<30 {
            do {
                _ = try await withK2Timeout(0.8) { () -> Bool in
                    let task = Task {
                        _ = try? await transport.perform(KimiHTTPRequest(
                            url: url,
                            method: "POST",
                            body: Data(repeating: 0x43, count: 64 * 1024),
                            uploadProgress: { _, _ in }
                        ))
                    }
                    let delayMs = (round * 7 + 3) % 6
                    try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
                    task.cancel()
                    _ = await task.value
                    return true
                }
            } catch is K2TimeoutError {
                Issue.record("第 \(round) 轮取消/完成并发竞争在 0.8s 内未完成（continuation 泄漏挂起）")
                return
            }
        }
    }

    // MARK: - Important 3: URLSessionKimiTransport.frames() 结束语义

    @Test("未 open 直接 frames() 立即正常结束")
    func framesBeforeOpenFinishesImmediately() async throws {
        let ws = URLSessionKimiTransport(handshakeTimeout: 2)
        let finished = try await withK2Timeout(0.5) { () -> Bool in
            for try await _ in ws.frames() {}
            return true
        }
        #expect(finished == true)
    }

    @Test("open 成功后 close（含幂等多次 close），随后多次 frames() 均立即正常结束")
    func framesAfterCloseFinishesImmediately() async throws {
        let server = try LoopbackTCPServer { request, connection in
            guard let key = request.headers["sec-websocket-key"] else { return }
            connection.acceptWebSocket(key: key)
            connection.sendText("hello")
            while let frame = connection.readWebSocketFrame(), frame.opcode != 0x8 {}
        }
        defer { server.stop() }

        let ws = URLSessionKimiTransport(handshakeTimeout: 2)
        try await ws.open(url: URL(string: server.wsBase + "/api/v1/ws")!, headers: [:])
        await ws.close()
        await ws.close()

        for _ in 0..<3 {
            let collected = try await withK2Timeout(0.5) { () -> [String] in
                var out: [String] = []
                for try await text in ws.frames() {
                    out.append(text)
                }
                return out
            }
            #expect(collected == [])
        }

        do {
            try await ws.send("after-close")
            Issue.record("close 后 send 应抛 notOpen")
        } catch let error as KimiWSError {
            #expect(error == .notOpen)
        }
    }

    @Test("open 握手失败（HTTP 401）后 frames() 立即结束")
    func framesAfterFailedOpenFinishesImmediately() async throws {
        let server = try LoopbackTCPServer { _, connection in
            connection.sendHTTP(LoopbackTCPServer.HTTPReply(
                status: 401,
                reason: "Unauthorized",
                headers: [("Content-Type", "text/plain")],
                body: Data("unauthorized".utf8)
            ))
        }
        defer { server.stop() }

        let ws = URLSessionKimiTransport(handshakeTimeout: 2)
        do {
            try await ws.open(url: URL(string: server.wsBase + "/api/v1/ws")!, headers: [:])
            Issue.record("401 握手不应成功")
        } catch is KimiWSError {
            // expected
        }

        let finished = try await withK2Timeout(0.5) { () -> Bool in
            for try await _ in ws.frames() {}
            return true
        }
        #expect(finished == true)
        await ws.close()
    }

    @Test("连续两次 open：第一个流被 finish（旧消费者退出），第二个流正常工作，close 后新 frames() 也结束")
    func consecutiveOpenFinishesFirstStreamAndSecondWorks() async throws {
        let server = try LoopbackTCPServer { request, connection in
            guard let key = request.headers["sec-websocket-key"] else { return }
            connection.acceptWebSocket(key: key)
            connection.sendText(request.path.hasSuffix("/first") ? "from-first" : "from-second")
            while let frame = connection.readWebSocketFrame(), frame.opcode != 0x8 {}
        }
        defer { server.stop() }

        let ws = URLSessionKimiTransport(handshakeTimeout: 2)
        try await ws.open(url: URL(string: server.wsBase + "/first")!, headers: [:])
        let firstStream = ws.frames()

        let firstConsumer = Task { () -> [String] in
            var items: [String] = []
            for try await text in firstStream { items.append(text) }
            return items
        }

        try await Task.sleep(nanoseconds: 30_000_000)
        try await withK2Timeout(2) {
            try await ws.open(url: URL(string: server.wsBase + "/second")!, headers: [:])
        }

        let firstItems = try await withK2Timeout(0.5) { try await firstConsumer.value }
        #expect(firstItems == ["from-first"])

        let secondItems = try await withK2Timeout(1) { () -> [String] in
            var items: [String] = []
            for try await text in ws.frames() {
                items.append(text)
                break
            }
            return items
        }
        #expect(secondItems == ["from-second"])

        await ws.close()
        let afterClose = try await withK2Timeout(0.5) { () -> Bool in
            for try await _ in ws.frames() {}
            return true
        }
        #expect(afterClose == true)
    }
}
#endif
