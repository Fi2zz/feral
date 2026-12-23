import Foundation
import KimiKit
import Testing

@testable import Feral

@Suite("Kimi /swarm 命令拦截与开关状态机", .serialized)
@MainActor
struct KimiSwarmCommandTests {
    private func makeStore(_ api: FakeRemoteAPI) async -> RemoteMonitorStore {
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
        api.setSwarmModeHandler = { _, _, enabled in
            RemoteSwarmModeState(enabled: enabled, revision: 10)
        }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("root")
        return store
    }

    @Test("解析 /swarm、on/off、/swarm 任务与非法前缀")
    func parsesCommands() {
        #expect(KimiSwarmCommand.parse("/swarm") == .toggle)
        #expect(KimiSwarmCommand.parse("  /swarm  ") == .toggle)
        #expect(KimiSwarmCommand.parse("/swarm ON") == .enable)
        #expect(KimiSwarmCommand.parse("/swarm off") == .disable)
        #expect(KimiSwarmCommand.parse("/swarm 派发两个 agent") == .run("派发两个 agent"))
        #expect(KimiSwarmCommand.parse("/swarmx") == nil)
        #expect(KimiSwarmCommand.parse("普通文本 /swarm") == nil)
    }

    @Test("/swarm 与 /swarm off 本地切换模式，不向模型发斜杠文本")
    func interceptsToggleCommands() async {
        let api = FakeRemoteAPI()
        let store = await makeStore(api)

        await store.send("/swarm")
        #expect(store.swarmModeEnabled)
        #expect(api.promptCalls.isEmpty)
        #expect(!store.messages.contains { $0.text.contains("/swarm") })
        #expect(store.commandNotice == "已开启 Swarm 模式")

        store.clearCommandNotice()
        await store.send("/swarm off")
        #expect(!store.swarmModeEnabled)
        #expect(api.promptCalls.isEmpty)
        #expect(store.commandNotice == "已关闭 Swarm 模式")
    }

    @Test("/swarm <任务> 先开启模式，再只发送任务正文并触发滚动回调")
    func interceptsRunCommand() async {
        let api = FakeRemoteAPI()
        let store = await makeStore(api)
        var appendedTexts: [String] = []

        await store.sendDraft(
            RemoteSendDraft(sessionID: "root", text: "/swarm 派发两个空任务 agent"),
            onUserMessageAppended: { _ in appendedTexts.append("called") }
        )

        #expect(store.swarmModeEnabled)
        let userTexts = store.messages.filter { $0.role == .user }.map(\.text)
        #expect(userTexts == ["派发两个空任务 agent"])
        #expect(appendedTexts.count == 1)
    }

    @Test("开关乐观立即生效，pending 期间忽略旧 WS 帧，失败回滚并写错误")
    func optimisticSwitchAndRollback() async {
        let api = FakeRemoteAPI()
        let store = await makeStore(api)
        api.setSwarmModeHandler = { _, _, enabled in
            try await Task.sleep(for: .milliseconds(100))
            return RemoteSwarmModeState(enabled: enabled, revision: 20)
        }

        let pending = Task { await store.setSwarmMode(true) }
        try? await Task.sleep(for: .milliseconds(15))
        #expect(store.swarmModeEnabled)
        store.handle(.swarmModeUpdated(sessionID: "root", enabled: false, revision: 11))
        #expect(store.swarmModeEnabled)
        await pending.value
        #expect(store.swarmModeEnabled)

        api.setSwarmModeHandler = { _, _, _ in
            try await Task.sleep(for: .milliseconds(40))
            throw RemoteError("relay 超时")
        }
        let failing = Task { await store.setSwarmMode(false) }
        try? await Task.sleep(for: .milliseconds(10))
        #expect(!store.swarmModeEnabled)
        await failing.value
        #expect(store.swarmModeEnabled)
        #expect(store.sendError != nil)
    }

    @Test("refs 乱序时按 1-based swarm_index 对齐任务项，mergeSubagent 同步实时摘要")
    func alignsSummariesBySwarmIndex() {
        let refs = [
            KimiAgentRef(agentId: "m2", role: "member", swarmIndex: 2),
            KimiAgentRef(agentId: "m1", role: "member", swarmIndex: 1),
        ]
        let layout = KimiSubagentSupport.swarmLayout(
            refs: refs, sessionID: "s1", input: .object(["items": .array([.string("任务A"), .string("任务B")])])
        )
        #expect(layout.ids == ["s1::m2", "s1::m1"])
        #expect(layout.summaries == ["任务B", "任务A"])

        var tool = RemoteTool(id: "sw", name: "AgentSwarm", status: .running, input: nil, output: nil)
        tool.mergeSubagent(RemoteSubagentToolInfo(
            sessionID: "s1::m2", sessionIDs: layout.ids, itemSummaries: layout.summaries
        ))
        #expect(tool.subagentItemSummaries == ["任务B", "任务A"])
    }
}
