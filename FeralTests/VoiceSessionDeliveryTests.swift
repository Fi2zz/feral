@testable import FeralSharedVoice
import Foundation
import Testing

@testable import Feral

@Suite("语音会话归属", .serialized)
struct VoiceSessionDeliveryTests {
    @Test("切会话、跨 server 与编辑转写均不写新会话")
    func mismatchedKeysDiscard() {
        let a = VoiceSessionKey.localConversation(UUID())
        let b = VoiceSessionKey.localConversation(UUID())
        #expect(VoiceTranscriptDelivery.decision(query: .init(
            text: "旧文本", boundKey: a, currentKey: b
        )) == .discardAndNotify)

        let remoteA = VoiceSessionKey.remote(serverID: "s1", sessionID: "same")
        let remoteB = VoiceSessionKey.remote(serverID: "s2", sessionID: "same")
        #expect(VoiceTranscriptDelivery.decision(query: .init(
            text: "远程", boundKey: remoteA, currentKey: remoteB, forEditing: true
        )) == .discardAndNotify)
    }

    @Test("同 key 普通转写空闲发送、忙碌留草稿、编辑只留草稿")
    func matchingKeyUsesHostBehavior() {
        let key = VoiceSessionKey.localDraft(UUID())
        #expect(VoiceTranscriptDelivery.decision(query: .init(
            text: "你好", boundKey: key, currentKey: key
        )) == .send("你好"))
        #expect(VoiceTranscriptDelivery.decision(query: .init(
            text: "你好", boundKey: key, currentKey: key, isSending: true
        )) == .keepDraft("你好"))
        #expect(VoiceTranscriptDelivery.decision(query: .init(
            text: "编辑", boundKey: key, currentKey: key, forEditing: true
        )) == .keepDraft("编辑"))
    }

    @MainActor
    @Test("显式目标 sessionID 不受 selectedSessionID 漂移影响")
    func explicitTargetSessionWins() async {
        let api = FakeRemoteAPI()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-target-\(UUID().uuidString)")
        let store = RemoteMonitorStore(
            server: RemoteServer(name: "Mac", url: "http://127.0.0.1:4096", token: "t"),
            api: api, cache: RemoteCache(root: root), persistServer: { _ in }
        )
        await store.send(to: "bound-A", text: "语音")
        #expect(api.promptCalls.first?.sessionID == "bound-A")
        #expect(api.promptCalls.count == 1)
    }

    @Test("缺少开始归属时保守丢弃")
    func missingBindingDiscards() {
        let key = VoiceSessionKey.localDraft(UUID())
        #expect(VoiceTranscriptDelivery.decision(query: .init(
            text: "未知", boundKey: nil, currentKey: key
        )) == .discardAndNotify)
    }
}
