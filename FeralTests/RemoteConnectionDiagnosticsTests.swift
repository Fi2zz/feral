import Foundation
import Testing

@testable import Feral

private final class StatusAuthHTTP: KimiAuthHTTP, @unchecked Sendable {
    var status = 500
    var body = Data(#"{"message":"gateway down"}"#.utf8)

    func postForm(
        path: String, fields: [String: String], headers: [String: String], allowErrorStatus: Bool
    ) async throws -> Data { body }

    func postFormWithStatus(
        path: String, fields: [String: String], headers: [String: String], allowErrorStatus: Bool
    ) async throws -> (Data, Int) { (body, status) }
}

@Suite("连接抗闪烁与诊断", .serialized)
struct RemoteConnectionDiagnosticsTests {
    @Test("掉线宽限期、首次连接、401 与 idle 投影规则")
    func bannerPolicyRules() {
        typealias P = RemoteMonitorStore.Phase
        #expect(RemoteConnectionBannerPolicy.visiblePhase(
            phase: .connecting, connectedOnce: false, outageElapsed: 0
        ) == .connecting)
        #expect(RemoteConnectionBannerPolicy.visiblePhase(
            phase: .disconnected("断"), connectedOnce: true, outageElapsed: 1
        ) == nil)
        #expect(RemoteConnectionBannerPolicy.visiblePhase(
            phase: .connecting, connectedOnce: true, outageElapsed: 4
        ) == .connecting)
        #expect(RemoteConnectionBannerPolicy.visiblePhase(
            phase: .unauthorized, connectedOnce: true, outageElapsed: 0
        ) == .unauthorized)
        #expect(RemoteConnectionBannerPolicy.visiblePhase(
            phase: .idle, connectedOnce: true, outageElapsed: nil
        ) == nil)
        #expect(RemoteConnectionBannerPolicy.visiblePhase(
            phase: .connecting, connectedOnce: true, outageElapsed: 0.06, grace: 0.05
        ) == .connecting)
        #expect(P.idle != .connected)
    }

    @Test("OC 错误分类与按地址 RTT 窗口")
    func ocClassificationAndRTT() {
        let dns = OCProbeClassifier.summary(
            error: RemoteError("DNS", urlErrorCode: URLError.Code.cannotFindHost.rawValue),
            address: "https://mac.ts.net"
        )
        #expect(dns.kind == .dns)
        #expect(dns.message.contains("Tailscale"))
        #expect(OCProbeClassifier.summary(
            error: RemoteError("tls", urlErrorCode: URLError.Code.secureConnectionFailed.rawValue),
            address: "https://10.0.0.2"
        ).kind == .tls)

        var samples: [String: [TimeInterval]] = [:]
        for value in [1.0, 2, 3, 4, 5, 6] {
            samples = RemoteRTTHistory.recording(value, in: samples, for: "a")
        }
        samples = RemoteRTTHistory.recording(100, in: samples, for: "b")
        #expect(samples["a"] == [2, 3, 4, 5, 6])
        #expect(samples["b"] == [100])
        #expect(abs(RemoteRTTHistory.mean(samples["a"]!)! - 4) < 0.001)
    }

    @Test("OC 诊断并发探测且按候选地址原顺序输出")
    func concurrentOCProbe() async {
        let server = RemoteServer(
            name: "Mac", url: "http://a:4096", token: "t",
            alternateURLs: ["http://b:4096"]
        )
        let api = FakeRemoteAPI()
        let counter = ConcurrentCounter()
        api.infoHandler = { _, url in
            await counter.enter()
            try? await Task.sleep(for: .milliseconds(url.contains("b") ? 15 : 40))
            await counter.leave()
            return RemoteServerInfo(version: "2", pid: nil, urls: nil)
        }
        let results = await RemoteDiagnosticsRunner.ocResults(server: server, api: api)
        #expect(results.map(\.address) == server.candidateURLs)
        #expect(results.allSatisfy { $0.ok })
        #expect(await counter.peak >= 2)
    }

    @Test("Kimi meta 校验失败为可编程错误类型")
    func metaGateErrorsAreTyped() async {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let client = KimiClient(
            server: testKimiServer(), auth: auth, session: MockRemoteServer.session(),
            transport: FakeKimiTransport()
        )
        for body in [
            #"{"code":0,"data":{"product":"other","server_version":"2.9.0","kimi_agent_protocol_version":"1.0"}}"#,
            #"{"code":0,"data":{"product":"kimi-code-cli","server_version":"2.9.0","kimi_agent_protocol_version":"2.0"}}"#,
            #"{"code":0,"data":{"product":"kimi-code-cli","server_version":"2.6.0","kimi_agent_protocol_version":"1.0"}}"#,
        ] {
            MockRemoteServer.json(body)
            do {
                _ = try await client.info(server: testKimiServer(), url: KimiRelay.origin)
                Issue.record("meta 门控不应通过")
            } catch is KimiMetaGateError {
            } catch {
                Issue.record("应抛 KimiMetaGateError，得到 \(error)")
            }
        }
    }

    @Test("token 刷新 500 保留凭证，401 与 invalid_grant 才清除")
    func refreshStatusProtectsCredentials() async throws {
        let http = StatusAuthHTTP()
        let store = TestKimiCredentialStore(testKimiCredential(
            expiresAt: Date().addingTimeInterval(-10)
        ))
        let auth = KimiAuthStore(
            http: http, credentials: store, deviceID: "d",
            userDefaults: UserDefaults(suiteName: "KimiDiagTests.\(UUID().uuidString)")!
        )
        do { _ = try await auth.bearerToken(forceRefresh: true) } catch {}
        #expect(store.credential != nil)

        http.status = 401
        http.body = Data(#"{"error":"invalid_grant"}"#.utf8)
        do { _ = try await auth.bearerToken(forceRefresh: true) } catch {}
        #expect(store.credential == nil)
    }

    @Test("Kimi 六层保留独立设备与 WS 证据，meta 校验错误不被误判网络")
    func kimiLayerEvidence() {
        let device = KimiDevice(deviceID: "dev-1", alias: "Mac", status: "online")
        let snapshot = KimiLiveStatus(
            openRequested: true, lastFrameAt: Date(),
            subscriptionPending: false, subscriptionAcknowledged: true, lastError: nil
        )
        let failed = KimiLayerBuilder.build(
            metaResult: .failure(URLError(.timedOut)),
            rttSamples: [],
            devicesResult: .success(KimiDeviceList(devices: [device], maxDevices: nil)),
            deviceID: "dev-1", live: snapshot
        )
        #expect(failed[3].kind == .ok)
        #expect(failed[5].kind == .ok)
        #expect(failed[4].kind == .blocked)

        let gateFailure = KimiLayerBuilder.build(
            metaResult: .failure(KimiMetaGateError.versionTooOld("2.6.0")),
            rttSamples: [], devicesResult: .success(KimiDeviceList(devices: [device], maxDevices: nil)),
            deviceID: "dev-1", live: snapshot
        )
        #expect(gateFailure[4].kind == .failed)
        #expect(gateFailure[4].detail.contains("2.6.0"))
    }

    @Test("Bridge Live 快照在收到帧与订阅确认后才转绿")
    func liveSnapshotEvidence() async throws {
        let transport = FakeKimiTransport()
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let client = KimiClient(
            server: testKimiServer(), auth: auth, session: MockRemoteServer.session(),
            transport: transport
        )
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: testKimiServer()), into: recorder)
        await client.focusSession("s1")
        for _ in 0..<100 where transport.openCount < 1 {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        try await _Concurrency.Task.sleep(for: .milliseconds(30))
        let initial = await client.liveStatusSnapshot()
        #expect(initial.openRequested)
        #expect(initial.lastFrameAt == nil)
        #expect(!initial.subscriptionAcknowledged)

        let requestID = transport.sent.compactMap { text -> String? in
            guard let data = text.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["type"] as? String == "subscribe"
            else { return nil }
            return json["request_id"] as? String
        }.last
        let id = try #require(requestID)
        transport.push("{\"type\":\"response\",\"request_id\":\"\(id)\",\"code\":0}")

        var after = await client.liveStatusSnapshot()
        for _ in 0..<100 where !after.subscriptionAcknowledged {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
            after = await client.liveStatusSnapshot()
        }
        #expect(after.lastFrameAt != nil)
        #expect(after.subscriptionAcknowledged)
        consumer.cancel()
        await client.stopLive()
    }
}

private actor ConcurrentCounter {
    private(set) var peak = 0
    private var current = 0
    func enter() { current += 1; peak = max(peak, current) }
    func leave() { current -= 1 }
}
