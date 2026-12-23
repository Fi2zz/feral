import Foundation
import KimiKit
import Testing

@testable import Feral

@Suite("Kimi Bridge Live 生命周期与任务控制", .serialized)
struct KimiLiveTests {
    @Test("连接带 Authorization，聚焦后订阅，收到 ping 回 pong")
    func handshakeAndPing() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        #expect(harness.transport.openURL?.path == "/devices/dev-1/api/v1/ws")
        #expect(harness.transport.openURL?.scheme == "wss")
        #expect(harness.transport.openHeaders["Authorization"] == "Bearer refresh-1")

        let subscribed = await harness.waitFor {
            harness.transport.sent.contains {
                $0.contains(#""type":"subscribe""#)
                    && $0.contains(#""session_id":"s1""#)
                    && $0.contains(#""main""#)
            }
        }
        #expect(subscribed)

        harness.push(#"{"type":"ping","nonce":"n-1"}"#)
        let pong = await harness.waitFor {
            harness.transport.sent.contains { $0.contains(#""type":"pong""#) && $0.contains("n-1") }
        }
        #expect(pong)
    }

    @Test("切换会话先退订旧会话再订阅新会话")
    func switchesSubscription() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))
        await harness.client.focusSession("s2")

        let ordered = await harness.waitFor {
            let sent = harness.transport.sent
            guard let unsubIdx = sent.lastIndex(where: {
                $0.contains(#""type":"unsubscribe""#) && $0.contains(#""session_id":"s1""#)
            }), let subIdx = sent.lastIndex(where: {
                $0.contains(#""type":"subscribe""#) && $0.contains(#""session_id":"s2""#)
            }) else { return false }
            return unsubIdx < subIdx
        }
        #expect(ordered)
    }

    @Test("K5 内部断线重连期间外层流保持打开，重连成功后续推帧")
    func internalReconnectKeepsOuterStreamOpen() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        let firstConnected = await harness.waitFor {
            harness.recorder.events.contains(.connected)
        }
        #expect(firstConnected)

        harness.transport.fail(RemoteError("closed"))
        let reopened = await harness.waitFor {
            harness.transport.openCount >= 2
                && harness.recorder.events.filter { $0 == .connected }.count >= 2
        }
        #expect(reopened)
        #expect(!harness.recorder.finished)
        #expect(harness.recorder.error == nil)

        harness.recorder.clearEvents()
        harness.push(#"{"type":"context","session_id":"s1","context_tokens":99,"max_context_tokens":1000}"#)
        let postFrame = await harness.waitFor {
            harness.recorder.events.contains { event in
                guard case let .contextUsage(usage) = event else { return false }
                return usage.tokens == 99 && usage.maxTokens == 1000
            }
        }
        #expect(postFrame)
    }

    @Test("单个消费者取消不杀共享连接，新订阅者可继续收事件")
    func multicastSurvivesSingleConsumerCancel() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        let secondRecorder = RemoteEventRecorder()
        let secondTask = consumeRemoteEvents(harness.client.events(server: harness.server), into: secondRecorder)
        defer { secondTask.cancel() }
        try await _Concurrency.Task.sleep(for: .milliseconds(40))

        // 取消第一个消费者（harness 自己的 consumer 取消后，共享 live 仍开）
        harness.recorder.clearEvents()
        // 直接再建第三个流模拟先订阅再取消：取消第一个消费者由单独 Task 验证
        let tempRecorder = RemoteEventRecorder()
        let tempTask = consumeRemoteEvents(harness.client.events(server: harness.server), into: tempRecorder)
        try await _Concurrency.Task.sleep(for: .milliseconds(30))
        tempTask.cancel()
        try await _Concurrency.Task.sleep(for: .milliseconds(50))

        #expect(await harness.client.liveStatusSnapshot().openRequested)

        harness.push(#"{"type":"context","session_id":"s1","context_tokens":77}"#)
        let secondGot = await harness.waitFor {
            secondRecorder.events.contains { event in
                if case let .contextUsage(usage) = event { return usage.tokens == 77 }
                return false
            }
        }
        #expect(secondGot)
        #expect(!secondRecorder.finished)
    }

    @Test("显式 stop 正常结束外层流，之后重新 events 再 start 可重启连接")
    func stopThenEventsRestartsCleanly() async throws {
        let harness = BridgeLiveHarness()
        #expect(await harness.start(focus: "s1"))
        await harness.client.live.stop()

        let finishedNormally = await harness.waitFor { harness.recorder.finished }
        #expect(finishedNormally)
        #expect(harness.recorder.error == nil)
        #expect(await harness.client.liveStatusSnapshot().openRequested == false)

        let openBefore = harness.transport.openCount
        let recorder2 = RemoteEventRecorder()
        let task2 = consumeRemoteEvents(harness.client.events(server: harness.server), into: recorder2)
        defer { task2.cancel() }
        try await _Concurrency.Task.sleep(for: .milliseconds(30))
        await harness.client.focusSession("s1")

        let restarted = await harness.waitFor {
            harness.transport.openCount > openBefore
                && recorder2.events.contains(.connected) && !recorder2.finished
        }
        #expect(restarted)
        await harness.client.stopLive()
    }

    @Test("上游流正常结束（外部 liveClient.stop）会结束外层流并可重启")
    func upstreamNormalEndFinishesConsumersAndRestarts() async throws {
        let transport = FakeKimiTransport()
        let server = testKimiServer()
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let configuration = KimiLiveConfiguration(
            responseTimeout: 0.5, reconnectBaseDelay: 0.05, reconnectJitterMax: 0
        )
        let client = KimiBridgeClient(
            server: server, auth: auth, session: MockRemoteServer.session(),
            transport: transport, liveConfiguration: configuration
        )
        let liveClient = KimiLiveClient(
            endpoint: KimiBridgeClient.makeEndpoint(for: server),
            transport: transport,
            tokenProvider: { _ in "access-1" },
            configuration: configuration
        )
        let bridge = KimiBridgeLive(liveClient: liveClient, rest: client.rest)
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(bridge.events(), into: recorder)
        defer {
            consumer.cancel()
            _Concurrency.Task { await bridge.stop() }
        }

        await bridge.setFocus("s1")
        for _ in 0..<100 where transport.openCount < 1 {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        #expect(await eventuallySync { recorder.events.contains(.connected) })

        await liveClient.stop()
        let finishedNormally = await eventuallySync { recorder.finished }
        #expect(finishedNormally, "上游流正常结束后外层消费者必须结束")
        #expect(recorder.error == nil)

        let openBefore = transport.openCount
        let recorder2 = RemoteEventRecorder()
        let consumer2 = consumeRemoteEvents(bridge.events(), into: recorder2)
        defer { consumer2.cancel() }
        await bridge.setFocus("s1")
        let restarted = await eventuallySync {
            transport.openCount > openBefore
                && recorder2.events.contains(.connected) && !recorder2.finished
        }
        #expect(restarted, "上游流正常结束后 bridge 应可重新启动")
    }

    @Test("焦点切换与 stop 清空 mainModel：新会话 context 先到不带旧模型")
    func focusSwitchAndStopClearMainModel() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))
        harness.recorder.clearEvents()

        harness.push(#"{"type":"agent","session_id":"s1","model":"kimi-code/k3-old"}"#)
        #expect(await harness.waitFor {
            harness.recorder.events.contains(.agentState(
                sessionID: "s1", model: "kimi-code/k3-old", thinking: nil, permissionMode: nil
            ))
        })
        harness.push(#"{"type":"context","session_id":"s1","context_tokens":10,"max_context_tokens":100}"#)
        #expect(await harness.waitFor {
            harness.recorder.events.contains { event in
                guard case let .contextUsage(usage) = event else { return false }
                return usage.tokens == 10 && usage.modelID == "kimi-code/k3-old"
            }
        })

        harness.recorder.clearEvents()
        await harness.client.focusSession("s2")
        try await _Concurrency.Task.sleep(for: .milliseconds(40))
        harness.push(#"{"type":"context","session_id":"s2","context_tokens":12,"max_context_tokens":200}"#)
        let newSessionNoOldModel = await harness.waitFor {
            harness.recorder.events.contains { event in
                guard case let .contextUsage(usage) = event else { return false }
                return usage.tokens == 12 && usage.modelID == nil && usage.maxTokens == 200
            }
        }
        #expect(newSessionNoOldModel, "焦点切换后旧会话 mainModel 不得泄漏到新会话 context")

        await harness.client.focusSession("s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(40))
        harness.recorder.clearEvents()
        harness.push(#"{"type":"agent","session_id":"s1","model":"kimi-code/k3-stop"}"#)
        #expect(await harness.waitFor {
            harness.recorder.events.contains(.agentState(
                sessionID: "s1", model: "kimi-code/k3-stop", thinking: nil, permissionMode: nil
            ))
        })

        await harness.client.stopLive()
        #expect(await harness.waitFor { harness.recorder.finished })
        harness.recorder.clearEvents()
        let openBefore = harness.transport.openCount
        let recorder2 = RemoteEventRecorder()
        let consumer2 = consumeRemoteEvents(harness.client.events(server: harness.server), into: recorder2)
        defer { consumer2.cancel() }
        await harness.client.focusSession("s1")
        #expect(await harness.waitFor { harness.transport.openCount > openBefore })
        harness.push(#"{"type":"context","session_id":"s1","context_tokens":15,"max_context_tokens":300}"#)
        let afterStopNoOldModel = await harness.waitFor {
            recorder2.events.contains { event in
                guard case let .contextUsage(usage) = event else { return false }
                return usage.tokens == 15 && usage.modelID == nil && usage.maxTokens == 300
            }
        }
        #expect(afterStopNoOldModel, "stop 后重启不得携带旧 mainModel")
    }

    @Test("stopShell 等待响应期间被取消时抛 CancellationError")
    func stopShellCancellationNormalized() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))
        harness.push(#"{"type":"task.list","session_id":"s1","tasks":[{"task_id":"sh1","kind":"shell","status":"running","command":"sleep 10"}]}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(60))

        let stopping = _Concurrency.Task {
            try await harness.client.stopShell(server: harness.server, directory: "/repo", shellID: "sh1")
        }
        _ = await waitForSent(harness.transport, needle: #""type":"task.stop""#)
        stopping.cancel()
        do {
            try await stopping.value
            Issue.record("取消不应成功")
        } catch {
            #expect(error is CancellationError)
        }
    }

    @Test("stopShell 等 response code 0 才成功，非 0 code 抛错")
    func stopShellWaitsAndValidatesCode() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))
        harness.push(#"{"type":"task.list","session_id":"s1","tasks":[{"task_id":"sh1","kind":"shell","status":"running","command":"sleep 10"}]}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(60))

        let bad = _Concurrency.Task {
            try await harness.client.stopShell(server: harness.server, directory: "/repo", shellID: "sh1")
        }
        let firstFrame = try #require(await waitForSent(harness.transport, needle: #""type":"task.stop""#))
        let id1 = try #require(requestID(in: firstFrame))
        harness.push(#"{"type":"response","request_id":"\#(id1)","code":7}"#)
        do {
            try await bad.value
            Issue.record("非 0 code 不应成功")
        } catch {
            #expect(error.localizedDescription.contains("7"))
        }

        let good = _Concurrency.Task {
            try await harness.client.stopShell(server: harness.server, directory: "/repo", shellID: "sh1")
        }
        var id2: String?
        for _ in 0..<200 {
            let matches = harness.transport.sent.compactMap { text -> String? in
                guard text.contains(#""type":"task.stop""#), let rid = requestID(in: text) else { return nil }
                return rid == id1 ? nil : rid
            }
            if let found = matches.last { id2 = found; break }
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        let requestID2 = try #require(id2)
        harness.push(#"{"type":"response","request_id":"\#(requestID2)","code":0}"#)
        try await good.value
    }

    @Test("stopShell 无响应超时抛错；连接断开时挂起停止立即失败")
    func stopShellTimeoutAndDisconnect() async throws {
        let config = KimiLiveConfiguration(
            responseTimeout: 0.12,
            reconnectBaseDelay: 0.5, reconnectJitterMax: 0
        )
        let harness = BridgeLiveHarness(configuration: config)
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))
        harness.push(#"{"type":"task.list","session_id":"s1","tasks":[{"task_id":"sh1","kind":"shell","status":"running","command":"sleep 10"}]}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(60))

        let startedAt = Date()
        do {
            try await harness.client.stopShell(server: harness.server, directory: "/repo", shellID: "sh1")
            Issue.record("超时任务不应成功")
        } catch {
            #expect(error.localizedDescription.contains("超时"))
        }
        #expect(Date().timeIntervalSince(startedAt) < 1.5)

        let beforeCount = harness.transport.sent.filter { $0.contains(#""type":"task.stop""#) }.count
        let hanging = _Concurrency.Task {
            try await harness.client.stopShell(server: harness.server, directory: "/repo", shellID: "sh1")
        }
        for _ in 0..<200 {
            if harness.transport.sent.filter({ $0.contains(#""type":"task.stop""#) }).count > beforeCount { break }
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        harness.transport.fail(RemoteError("socket closed"))
        do {
            try await hanging.value
            Issue.record("断线时挂起的 stop 应立即失败")
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test("upstreamEnded 重建错误保留 detailsJSON/errorDataJSON 与 401")
    func upstreamErrorPreservesDetailsAnd401() {
        let detailed = KimiError(
            code: 40911, message: "不可撤销", httpStatus: 409, semanticStatus: 409,
            detailsJSON: #"{"trace":"t-1"}"#,
            dataJSON: #"{"reason":"empty"}"#,
            kind: .undoUnavailable
        )
        let mapped = KimiBridgeLive.upstreamError(detailed)
        #expect(mapped.statusCode == 409)
        #expect(mapped.code == 40911)
        #expect(mapped.detailsJSON == #"{"trace":"t-1"}"#)
        #expect(mapped.errorDataJSON == #"{"reason":"empty"}"#)

        let auth = KimiError(
            code: 40101, message: "expired", httpStatus: 401,
            detailsJSON: #"{"trace":"t-2"}"#, kind: .authExpired
        )
        let mappedAuth = KimiBridgeLive.upstreamError(auth)
        #expect(mappedAuth.statusCode == 401)
        #expect(mappedAuth.detailsJSON == #"{"trace":"t-2"}"#)
    }

    @Test("拒绝非官方 relay 的 websocket 地址，绝不发起 WS open")
    func rejectsForeignWebSocketHost() async throws {
        let evil = RemoteServer(
            name: "Evil", url: "https://evil.example", token: "",
            provider: .kimiCode, deviceID: "dev-1"
        )
        let harness = BridgeLiveHarness(server: evil)
        defer { _Concurrency.Task { await harness.stop() } }
        await harness.client.focusSession("s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(150))
        #expect(harness.transport.openCount == 0)
    }

    private func requestID(in frame: String) -> String? {
        guard let data = frame.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object["request_id"] as? String
    }

    private func waitForSent(_ transport: FakeKimiTransport, needle: String) async -> String? {
        for _ in 0..<200 {
            if let frame = transport.sent.last(where: { $0.contains(needle) }) {
                return frame
            }
            try? await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        return nil
    }
}
