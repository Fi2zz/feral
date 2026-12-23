import Foundation
import KimiKit
import Testing

@testable import Feral

@Suite("Kimi Swarm 模式与多成员卡片", .serialized)
@MainActor
struct KimiSwarmModeTests {
    private func auth() -> KimiAuthStore {
        KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
    }

    @Test("agent 帧经桥接解析 swarm_mode 与 profile_revision")
    func agentFrameCarriesSwarmMode() async throws {
        let transport = FakeKimiTransport()
        let client = KimiClient(
            server: testKimiServer(), auth: auth(), session: MockRemoteServer.session(),
            transport: transport
        )
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: testKimiServer()), into: recorder)
        defer {
            consumer.cancel()
            _Concurrency.Task { await client.stopLive() }
        }
        await client.focusSession("s1")
        for _ in 0..<100 where transport.openCount < 1 {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        transport.push(#"""
        {"type":"agent","session_id":"s1","agent_id":"main","model":"k2","swarm_mode":true,"profile_revision":4}
        """#)
        let ok = await eventuallySync {
            recorder.events.contains(.swarmModeUpdated(sessionID: "s1", enabled: true, revision: 4))
        }
        #expect(ok)
        #expect(recorder.events.contains(.agentState(
            sessionID: "s1", model: "k2", thinking: nil, permissionMode: nil
        )))
    }

    @Test("setSwarmMode 发 profile agent_config.swarm_mode 并读取返回状态")
    func clientSetsSwarmMode() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path.hasSuffix("/api/v1/sessions/s1/profile") == true)
            #expect(request.httpMethod == "POST")
            let data = MockRemoteServer.body(of: request) ?? Data()
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let config = json?["agent_config"] as? [String: Any]
            #expect(config?["swarm_mode"] as? Bool == true)
            return (200, Data(#"{"code":0,"msg":"ok","data":{"agent":{"swarm_mode":true,"profile_revision":7}}}"#.utf8))
        }
        let client = KimiClient(
            server: testKimiServer(), auth: auth(), session: MockRemoteServer.session()
        )
        let state = try await client.setSwarmMode(server: testKimiServer(), sessionID: "s1", enabled: true)
        #expect(state == RemoteSwarmModeState(enabled: true, revision: 7))
    }

    @Test("Store 开关状态带 revision 防乱序，切会话重置，OC 不支持")
    func storeSwarmModeLifecycle() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        let root = RemoteSession(
            id: "root", projectID: "p", title: "Root", directory: "/a",
            updatedAt: Date(timeIntervalSince1970: 1), idleMilliseconds: nil,
            viewedMilliseconds: nil, model: nil, parentID: nil
        )
        api.sessionsHandler = { _ in [root] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        api.sessionHandler = { _, _ in root }

        let kimiStore = RemoteMonitorStore(
            server: testKimiServer(), api: api, persistServer: { _ in }, sleep: { _ in }
        )
        await kimiStore.connect()
        await kimiStore.select("root")
        #expect(kimiStore.swarmModeSupported)
        #expect(!kimiStore.swarmModeEnabled)

        api.setSwarmModeHandler = { _, _, enabled in
            RemoteSwarmModeState(enabled: enabled, revision: 10)
        }
        await kimiStore.setSwarmMode(true)
        #expect(kimiStore.swarmModeEnabled)

        kimiStore.handle(.swarmModeUpdated(sessionID: "root", enabled: false, revision: 9))
        #expect(kimiStore.swarmModeEnabled)
        kimiStore.handle(.swarmModeUpdated(sessionID: "root", enabled: false, revision: 11))
        #expect(!kimiStore.swarmModeEnabled)

        api.setSwarmModeHandler = { _, _, _ in throw RemoteError("denied") }
        await kimiStore.setSwarmMode(true)
        #expect(!kimiStore.swarmModeEnabled)
        #expect(kimiStore.sendError != nil)

        api.messagesHandler = { _, sessionID, _ in
            RemoteMessagesPage(messages: [
                RemoteMessage(id: sessionID, role: .assistant, tools: [
                    RemoteTool(
                        id: "sw", name: "AgentSwarm", status: .running, input: nil, output: nil,
                        subagentSessionID: "s::m1",
                        subagentDescription: "并行调研",
                        subagentSessionIDs: ["s::m1", "s::m2"]
                    )
                ])
            ])
        }
        let parentIDs = ["s::m1": Optional("root"), "s::m2": Optional("root")]
        let summary = RemoteSubagentPresenter.barSummary(
            rootSessionID: "root", parentIDs: parentIDs, tools: [],
            subagentSessions: [:], activeSessionIDs: ["s::m1", "s::m2"],
            pendingPermissions: [], pendingForms: [], supportsSubagents: true
        )
        #expect(summary.active == 2)
    }

    @Test("AgentSwarm 多个 member refs 展开为独立成员卡且 phase/任务互不串扰")
    func swarmMemberCards() throws {
        let item = try JSONDecoder().decode(KimiItem.self, from: Data(#"""
        {"type":"tool_call","item_id":"sw1","step_index":0,"name":"AgentSwarm","status":"ended",
         "outcome":"completed","input":{"description":"调研","items":["查登录","查支付"]},
         "display":{"kind":"agent_call","agent_name":"swarm (2 subagents)","prompt":"调研"},
         "agent_refs":[
           {"agent_id":"m1","role":"member","swarm_index":1},
           {"agent_id":"m2","role":"member","swarm_index":2}
         ]}
        """#.utf8))
        let vm = KimiToolPresenter.viewModel(from: item, sessionID: "s1")
        let tool = KimiBridgeMapper.tool(from: vm, rootSessionID: "s1", sourceItem: item)
        #expect(tool.subagentSessionIDs == ["s1::m1", "s1::m2"])

        let cards = RemoteSubagentPresenter.cards(
            tools: [tool], subagentSessions: [:],
            activeSessionIDs: ["s1::m2"],
            pendingPermissions: [], pendingForms: [], supportsSubagents: true,
            subagentActivity: ["s1::m2": "执行命令"]
        )
        #expect(cards.count == 2)
        #expect(cards[0].title == "成员 1" && cards[1].title == "成员 2")
        #expect(cards[0].detail == "查登录" && cards[1].detail == "查支付")
        #expect(cards[0].sessionID == "s1::m1" && cards[1].sessionID == "s1::m2")
        #expect(cards[0].phase == .done)
        #expect(cards[1].phase == .running && cards[1].activity == "执行命令")
    }
}
