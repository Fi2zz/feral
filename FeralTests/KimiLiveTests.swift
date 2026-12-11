import Foundation
import Testing

@testable import Feral

@Suite("Kimi WebSocket 连接")
struct KimiLiveTests {
    private func auth() -> KimiAuthStore {
        KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
    }

    @Test("连接带 Authorization，聚焦后订阅，收到 ping 回 pong")
    func handshakeAndPing() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: testKimiServer(),
            auth: auth(),
            transport: transport,
            clientID: "client-1"
        )
        let stream = live.events()
        let collector = _Concurrency.Task {
            var events: [RemoteEvent] = []
            do {
                for try await event in stream { events.append(event) }
            } catch {}
            return events
        }

        await live.focus(sessionID: "s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(120))

        #expect(transport.openURL?.absoluteString
                == "wss://code-rc.kimi.com/devices/dev-1/api/v1/ws?client_id=client-1")
        #expect(transport.openHeaders["Authorization"] == "Bearer refresh-1")
        #expect(transport.sent.contains {
            $0.contains(#""type":"subscribe""#)
                && $0.contains(#""session_id":"s1""#)
                && $0.contains(#""agent_ids":["main"]"#)
        })

        transport.push(#"{"type":"ping","nonce":"n-1"}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(120))
        #expect(transport.sent.contains { $0.contains(#""type":"pong""#) && $0.contains(#""nonce":"n-1""#) })

        transport.push(#"{"type":"context","session_id":"s1","context_tokens":7}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(120))
        collector.cancel()
        _ = await collector.value
        #expect(transport.openURL != nil)
    }

    @Test("切换会话先退订再订阅")
    func switchesSubscription() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: testKimiServer(),
            auth: auth(),
            transport: transport,
            clientID: "client-1"
        )
        let stream = live.events()
        let consumer = _Concurrency.Task {
            do { for try await _ in stream {} } catch {}
        }
        await live.focus(sessionID: "s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(80))
        await live.focus(sessionID: "s2")
        try await _Concurrency.Task.sleep(for: .milliseconds(80))

        #expect(transport.sent.contains { $0.contains(#""type":"unsubscribe""#) && $0.contains(#""session_id":"s1""#) })
        #expect(transport.sent.contains { $0.contains(#""type":"subscribe""#) && $0.contains(#""session_id":"s2""#) })
        consumer.cancel()
    }

    @Test("断开后重新 events 会重新连接并订阅")
    func reconnects() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: testKimiServer(),
            auth: auth(),
            transport: transport,
            clientID: "client-1"
        )
        let first = live.events()
        let firstConsumer = _Concurrency.Task {
            do { for try await _ in first {} } catch {}
        }
        await live.focus(sessionID: "s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        transport.fail(RemoteError("closed"))
        try await _Concurrency.Task.sleep(for: .milliseconds(100))

        let second = live.events()
        let secondConsumer = _Concurrency.Task {
            do { for try await _ in second {} } catch {}
        }
        await live.focus(sessionID: "s2")
        try await _Concurrency.Task.sleep(for: .milliseconds(100))

        #expect(transport.openCount == 2)
        #expect(transport.sent.contains { $0.contains(#""session_id":"s2""#) })
        firstConsumer.cancel()
        secondConsumer.cancel()
    }

    @Test("取消消费者后重新 events 会重连")
    func restartsAfterConsumerCancel() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: testKimiServer(), auth: auth(), transport: transport, clientID: "client-1"
        )
        let stream = live.events()
        let consumer = _Concurrency.Task {
            do { for try await _ in stream {} } catch {}
        }
        await live.focus(sessionID: "s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        consumer.cancel()
        try await _Concurrency.Task.sleep(for: .milliseconds(100))

        let second = live.events()
        let secondConsumer = _Concurrency.Task {
            do { for try await _ in second {} } catch {}
        }
        await live.focus(sessionID: "s2")
        try await _Concurrency.Task.sleep(for: .milliseconds(100))

        #expect(transport.openCount == 2)
        #expect(transport.sent.contains { $0.contains(#""session_id":"s2""#) })
        secondConsumer.cancel()
    }

    @Test("停止任务等到 response code 0 才返回")
    func stopWaitsForResponse() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: testKimiServer(), auth: auth(), transport: transport,
            clientID: "client-1", responseTimeout: .seconds(2)
        )
        let stream = live.events()
        let consumer = _Concurrency.Task {
            do { for try await _ in stream {} } catch {}
        }
        await live.focus(sessionID: "s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(80))

        let stop = _Concurrency.Task { try await live.stopTask("sh1") }
        let frame = try await waitForFrame(transport, containing: #""type":"task.stop""#)
        let id = try #require(requestID(in: frame))
        transport.push(#"{"type":"response","request_id":"\#(id)","code":0}"#)

        try await stop.value
        consumer.cancel()
    }

    @Test("停止任务 response 非 0 时抛错")
    func stopThrowsOnErrorCode() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: testKimiServer(), auth: auth(), transport: transport,
            clientID: "client-1", responseTimeout: .seconds(2)
        )
        let stream = live.events()
        let consumer = _Concurrency.Task {
            do { for try await _ in stream {} } catch {}
        }
        await live.focus(sessionID: "s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(80))

        let stop = _Concurrency.Task { try await live.stopTask("sh1") }
        let frame = try await waitForFrame(transport, containing: #""type":"task.stop""#)
        let id = try #require(requestID(in: frame))
        transport.push(#"{"type":"response","request_id":"\#(id)","code":7}"#)

        do {
            try await stop.value
            Issue.record("非 0 code 不该成功")
        } catch {
            #expect(error.localizedDescription.contains("7"))
        }
        consumer.cancel()
    }

    @Test("停止任务没有 response 时超时抛错")
    func stopTimesOut() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: testKimiServer(), auth: auth(), transport: transport,
            clientID: "client-1", responseTimeout: .milliseconds(100)
        )
        let stream = live.events()
        let consumer = _Concurrency.Task {
            do { for try await _ in stream {} } catch {}
        }
        await live.focus(sessionID: "s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(80))

        do {
            try await live.stopTask("sh1")
            Issue.record("没有 response 不该成功")
        } catch {
            #expect(error.localizedDescription.contains("超时"))
        }
        consumer.cancel()
    }

    @Test("连接断开时挂起的停止任务立即失败")    func stopFailsWhenConnectionCloses() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: testKimiServer(), auth: auth(), transport: transport,
            clientID: "client-1", responseTimeout: .seconds(5)
        )
        let stream = live.events()
        let consumer = _Concurrency.Task {
            do { for try await _ in stream {} } catch {}
        }
        await live.focus(sessionID: "s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(80))

        let stop = _Concurrency.Task { try await live.stopTask("sh1") }
        _ = try await waitForFrame(transport, containing: #""type":"task.stop""#)
        transport.fail(RemoteError("closed"))

        do {
            try await stop.value
            Issue.record("连接断开时不该成功")
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
        consumer.cancel()
    }

    @Test("拒绝非官方 relay 的 websocket 地址")
    func rejectsForeignWebSocketHost() async throws {
        let evil = RemoteServer(
            name: "Evil", url: "https://evil.example", token: "",
            provider: .kimiCode, deviceID: "dev-1"
        )
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: evil, auth: auth(), transport: transport, clientID: "client-1"
        )

        let stream = live.events()
        let consumer = _Concurrency.Task {
            do { for try await _ in stream {} } catch {}
        }
        try await _Concurrency.Task.sleep(for: .milliseconds(150))
        consumer.cancel()

        #expect(transport.openCount == 0)
    }

    private func requestID(in frame: String) -> String? {
        guard let data = frame.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object["request_id"] as? String
    }

    private func waitForFrame(
        _ transport: FakeKimiTransport, containing needle: String
    ) async throws -> String {
        for _ in 0..<200 {
            if let frame = transport.sent.last(where: { $0.contains(needle) }) {
                return frame
            }
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        throw RemoteError("没有等到 \(needle)")
    }
}
