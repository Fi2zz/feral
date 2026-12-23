import Foundation
import Testing
@testable import KimiKit

#if os(macOS)
private struct TestTimeoutError: Error {}

private func withTestTimeout<T: Sendable>(
    _ seconds: TimeInterval,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw TestTimeoutError()
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw TestTimeoutError() }
        return value
    }
}

@Suite("KimiKit WebSocket Transport")
struct WSTransportTests {
    @Test("FakeKimiTransport 满足 KimiTransport 四方法契约")
    func fakeTransportProtocolContract() async throws {
        let transport: any KimiTransport = FakeKimiTransport()
        let fake = transport as! FakeKimiTransport

        // 模拟流结束后断流抛错
        let stream = transport.frames()
        async let consumeError: Void = {
            do {
                for try await _ in stream {}
            } catch let error as KimiWSError {
                #expect(error == .handshakeFailed(status: 401, message: "denied"))
                return
            }
            Issue.record("流应抛错结束而不是正常结束")
        }()
        try await Task.sleep(nanoseconds: 20_000_000)
        try await transport.open(
            url: URL(string: "wss://code-rc.kimi.com/devices/d1/api/v1/ws")!,
            headers: ["Authorization": "Bearer r1"]
        )
        fake.push("{\"type\":\"ping\"}")
        fake.fail(KimiWSError.handshakeFailed(status: 401, message: "denied"))
        try await consumeError

        #expect(fake.openCount == 1)
        #expect(fake.openHeaders["Authorization"] == "Bearer r1")

        // close 幂等且结束流
        await transport.close()
        await transport.close()
        #expect(fake.closeCount == 2)
        try await transport.send("{\"a\":1}")
        #expect(fake.sent == ["{\"a\":1}"])
        #expect(fake.sentJSONObjects.first?["a"] as? Int == 1)
    }

    @Test("FakeKimiTransport openErrors 队列模拟首次 401 后重试成功（供 K5 复用）")
    func fakeTransportOpenErrorQueue() async throws {
        let fake = FakeKimiTransport()
        fake.openErrors = [KimiWSError.handshakeFailed(status: 401, message: "expired")]
        do {
            try await fake.open(url: URL(string: "wss://example.com/ws")!, headers: [:])
            Issue.record("第一次 open 应抛 401")
        } catch let error as KimiWSError {
            #expect(error == .handshakeFailed(status: 401, message: "expired"))
        }
        try await fake.open(url: URL(string: "wss://example.com/ws")!, headers: [:])
        #expect(fake.openCount == 2)
    }

    @Test("URLSessionKimiTransport 等握手 101 成功后才返回，收发文本/二进制帧，close 幂等")
    func realHandshakeAndFrames() async throws {
        let authHeaderBox = LockedString()
        let hadSubprotocolBox = LockedBool()

        let server = try LoopbackTCPServer { request, connection in
            authHeaderBox.set(request.headers["authorization"] ?? "")
            hadSubprotocolBox.set(request.headers["sec-websocket-protocol"] != nil)
            guard let key = request.headers["sec-websocket-key"] else { return }
            connection.acceptWebSocket(key: key)
            connection.sendText("{\"type\":\"welcome\"}")
            connection.sendWebSocketFrame(opcode: 0x2, payload: Data("binary-frame".utf8))
            while let frame = connection.readWebSocketFrame() {
                if frame.opcode == 0x8 {
                    connection.sendWebSocketFrame(opcode: 0x8, payload: frame.payload)
                    return
                }
                if frame.opcode == 0x1 {
                    connection.sendWebSocketFrame(opcode: 0x1, payload: frame.payload)
                }
            }
        }
        defer { server.stop() }

        let ws = URLSessionKimiTransport(handshakeTimeout: 3)
        try await ws.open(
            url: URL(string: server.wsBase + "/api/v1/ws")!,
            headers: ["Authorization": "Bearer r-token"]
        )

        #expect(authHeaderBox.value == "Bearer r-token")
        #expect(hadSubprotocolBox.value == false)

        let stream = ws.frames()
        let expectedEcho = "{\"type\":\"subscribe\",\"request_id\":\"r1\"}"
        let received = try await withTestTimeout(3) {
            var iterator = stream.makeAsyncIterator()
            var out: [String] = []
            if let first = try await iterator.next() { out.append(first) }
            if let second = try await iterator.next() { out.append(second) }
            try await ws.send(expectedEcho)
            if let third = try await iterator.next() { out.append(third) }
            return out
        }
        #expect(received == ["{\"type\":\"welcome\"}", "binary-frame", expectedEcho])

        await ws.close()
        await ws.close()
        do {
            try await ws.send("after-close")
            Issue.record("close 后 send 应抛 notOpen")
        } catch let error as KimiWSError {
            #expect(error == .notOpen)
        }
    }

    @Test("握手被 HTTP 401 / 403 拒绝时抛 KimiWSError.handshakeFailed 带准确状态码")
    func realHandshakeHTTPStatusFailure() async throws {
        for status in [401, 403] {
            let server = try LoopbackTCPServer { request, connection in
                // 非 HTTP upgrade 请求不走这里；仅 upgrade 返回错误
                _ = request
                connection.sendHTTP(LoopbackTCPServer.HTTPReply(
                    status: status,
                    reason: status == 401 ? "Unauthorized" : "Forbidden",
                    headers: [("Content-Type", "text/plain")],
                    body: Data("rejected".utf8)
                ))
            }
            defer { server.stop() }

            let ws = URLSessionKimiTransport(handshakeTimeout: 3)
            do {
                try await withTestTimeout(4) {
                    try await ws.open(
                        url: URL(string: server.wsBase + "/devices/d1/api/v1/ws")!,
                        headers: ["Authorization": "Bearer expired"]
                    )
                }
                Issue.record("HTTP \(status) 握手不应成功")
            } catch let error as KimiWSError {
                guard case let .handshakeFailed(code, message) = error else {
                    Issue.record("期望 handshakeFailed，得到 \(error)")
                    return
                }
                #expect(code == status)
                #expect(!message.isEmpty)
            }
            do {
                try await ws.send("x")
                Issue.record("握手失败后未 open，send 应抛 notOpen")
            } catch let error as KimiWSError {
                #expect(error == .notOpen)
            }
            await ws.close()
        }
    }

    @Test("重复 open 结束旧 stream（老消费方不永久挂起）且新连接收到帧")
    func reopenFinishesOldStream() async throws {
        let server = try LoopbackTCPServer { request, connection in
            guard let key = request.headers["sec-websocket-key"] else { return }
            connection.acceptWebSocket(key: key)
            if request.path.hasSuffix("/one") {
                connection.sendText("from-one")
            } else {
                connection.sendText("from-two")
            }
            while let frame = connection.readWebSocketFrame() {
                if frame.opcode == 0x8 {
                    connection.sendWebSocketFrame(opcode: 0x8, payload: frame.payload)
                    return
                }
            }
        }
        defer { server.stop() }

        let ws = URLSessionKimiTransport(handshakeTimeout: 3)
        try await ws.open(url: URL(string: server.wsBase + "/one")!, headers: [:])
        let oldStream = ws.frames()

        let consumer = Task { () -> Bool in
            do {
                for try await _ in oldStream {
                    // 消费直到旧流被 finish
                }
                return true
            } catch {
                return false
            }
        }

        // 等旧流首帧送达消费者，再发起第二次 open
        try await Task.sleep(nanoseconds: 50_000_000)
        try await withTestTimeout(4) {
            try await ws.open(url: URL(string: server.wsBase + "/two")!, headers: [:])
        }

        let finishedCleanly = try await withTestTimeout(2) {
            await consumer.value
        }
        #expect(finishedCleanly)

        let newFrames = try await withTestTimeout(3) {
            var values: [String] = []
            for try await text in ws.frames() {
                values.append(text)
                break
            }
            return values
        }
        #expect(newFrames == ["from-two"])
        await ws.close()
    }

    @Test("握手超时抛错且后续迟到的关闭回调不重复 resume continuation")
    func handshakeTimeoutAndLateCallback() async throws {
        let server = try LoopbackTCPServer { _, connection in
            // 不回应握手；每 20ms 检查连接是否已被客户端关闭，关闭后退出线程
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline, !connection.isClosed {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        defer { server.stop() }

        let ws = URLSessionKimiTransport(handshakeTimeout: 0.25)
        let start = Date()
        do {
            try await withTestTimeout(3) {
                try await ws.open(url: URL(string: server.wsBase + "/blackhole")!, headers: [:])
            }
            Issue.record("黑洞服务器握手不应成功")
        } catch let error as KimiWSError {
            guard case .handshakeFailed = error else {
                Issue.record("期望 handshakeFailed 超时，得到 \(error)")
                return
            }
        }
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed < 2.0)

        // 等待一段时间确保超时后才到的 didComplete 回调不会触发二次 resume 崩溃
        try await Task.sleep(nanoseconds: 400_000_000)
        await ws.close()
        await ws.close()
    }
    @Test("前一次 open 仍在握手中时发起新 open 或 close，旧 open 必须立即失败返回而不挂起")
    func supersededPendingHandshakeResolves() async throws {
        let server = try LoopbackTCPServer { request, connection in
            if request.path.hasSuffix("/slow") {
                let deadline = Date().addingTimeInterval(4)
                while Date() < deadline, !connection.isClosed {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                return
            }
            guard let key = request.headers["sec-websocket-key"] else { return }
            connection.acceptWebSocket(key: key)
            connection.sendText("ready")
            while let frame = connection.readWebSocketFrame(), frame.opcode != 0x8 {}
        }
        defer { server.stop() }

        // 场景 1：慢握手中途被新 open 取代
        let ws1 = URLSessionKimiTransport(handshakeTimeout: 5)
        let firstOpen = Task {
            try await ws1.open(url: URL(string: server.wsBase + "/slow")!, headers: [:])
        }
        try await Task.sleep(nanoseconds: 80_000_000)
        try await withTestTimeout(2) {
            try await ws1.open(url: URL(string: server.wsBase + "/fast")!, headers: [:])
        }
        do {
            _ = try await withTestTimeout(1.5) { try await firstOpen.value }
            Issue.record("被取代的慢 open 不应成功")
        } catch is TestTimeoutError {
            Issue.record("被取代的旧 open 永久挂起（continuation 泄漏）")
        } catch {}

        // 场景 2：慢握手中途被 close 取消
        let ws2 = URLSessionKimiTransport(handshakeTimeout: 5)
        let secondOpen = Task {
            try await ws2.open(url: URL(string: server.wsBase + "/slow")!, headers: [:])
        }
        try await Task.sleep(nanoseconds: 80_000_000)
        await ws2.close()
        do {
            _ = try await withTestTimeout(1.5) { try await secondOpen.value }
            Issue.record("close 后的 open 不应成功")
        } catch is TestTimeoutError {
            Issue.record("close 后旧 open 永久挂起（continuation 泄漏）")
        } catch {}
    }
    @Test("并发多个 open 同时打到同一 transport：不串流、不崩溃、最终连接可用")
    func concurrentOpenCallsDoNotCorruptState() async throws {
        let server = try LoopbackTCPServer { request, connection in
            guard let key = request.headers["sec-websocket-key"] else { return }
            connection.acceptWebSocket(key: key)
            if let marker = request.queryItems.first(where: { $0.name == "m" })?.value {
                connection.sendText("hello-\(marker)")
            }
            while let frame = connection.readWebSocketFrame(), frame.opcode != 0x8 {}
        }
        defer { server.stop() }

        let ws = URLSessionKimiTransport(handshakeTimeout: 3)
        let port = server.port
        // 多轮并发 open 冲击共享状态切换路径；被取代的 open 应抛错退出而非挂起
        try await withTestTimeout(10) {
            for round in 0..<5 {
                await withTaskGroup(of: Void.self) { group in
                    for index in 0..<8 {
                        group.addTask {
                            let url = URL(string: "ws://127.0.0.1:\(port)/sock?m=r\(round)-\(index)")!
                            _ = try? await ws.open(url: url, headers: [:])
                        }
                    }
                }
            }
        }

        let finalURL = URL(string: "ws://127.0.0.1:\(port)/sock?m=final")!
        try await ws.open(url: finalURL, headers: [:])
        let firstFrame = try await withTestTimeout(3) { () -> String? in
            var iterator = ws.frames().makeAsyncIterator()
            return try await iterator.next()
        }
        #expect(firstFrame == "hello-final")
        await ws.close()
    }

    @Test("带着取消标记进入 open 的 Task 立即失败返回不挂起（onCancel 先于 setContinuation 顺序）")
    func alreadyCancelledTaskOpenNeverHangs() async throws {
        let server = try LoopbackTCPServer { request, connection in
            guard let key = request.headers["sec-websocket-key"] else { return }
            connection.acceptWebSocket(key: key)
            while let frame = connection.readWebSocketFrame(), frame.opcode != 0x8 {}
        }
        defer { server.stop() }

        let ws = URLSessionKimiTransport(handshakeTimeout: 5)
        let url = URL(string: server.wsBase + "/ws")!

        for _ in 0..<20 {
            // group.cancelAll() 后 addTask：子任务一开始 isCancelled == true，withTaskCancellationHandler 的 onCancel 立即触发
            let result: Bool = await withTaskGroup(of: Bool.self) { group in
                group.cancelAll()
                group.addTask {
                    do {
                        try await ws.open(url: url, headers: [:])
                        return false
                    } catch {
                        return true
                    }
                }
                guard let first = await group.next() else { return false }
                group.cancelAll()
                return first
            }
            #expect(result == true)
        }
        await ws.close()
    }

    @Test("握手成功后服务端直接断 TCP（无 close 帧），frames() 在 2s 内结束而不永久挂起")
    func postOpenServerDisconnectTerminatesFrames() async throws {
        let wsServer = try LoopbackTCPServer { request, connection in
            guard let key = request.headers["sec-websocket-key"] else { return }
            connection.acceptWebSocket(key: key)
            connection.sendText("last-word")
            // 不给 close frame，直接由 defer 关闭底层 socket —— 通过提前返回 LoopbackTCPServer 关闭连接
        }
        defer { wsServer.stop() }

        let ws = URLSessionKimiTransport(handshakeTimeout: 3)
        try await ws.open(url: URL(string: wsServer.wsBase + "/api/v1/ws")!, headers: [:])
        let outcome = try await withTestTimeout(3) { () -> (frames: [String], threw: Bool) in
            var texts: [String] = []
            do {
                for try await text in ws.frames() {
                    texts.append(text)
                }
                return (texts, false)
            } catch {
                return (texts, true)
            }
        }
        #expect(outcome.frames.first == "last-word")
        // 断连后流必须终止（throw 或 clean finish 均可，但不能挂起）
        _ = outcome.threw
        await ws.close()
    }
}

private final class LockedString: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = ""
    func set(_ value: String) { lock.withLock { stored = value } }
    var value: String { lock.withLock { stored } }
}

private final class LockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    func set(_ value: Bool) { lock.withLock { stored = value } }
    var value: Bool { lock.withLock { stored } }
}
#endif

