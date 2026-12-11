import Foundation
import Testing

@testable import Feral

@Suite("远程发送滚动锚点", .serialized)
struct RemoteScrollPinTests {
    private let server = RemoteServer(
        name: "Mac",
        url: "http://127.0.0.1:4096",
        token: "tok"
    )

    @Test("发送时先回调本地用户消息 id，再走网络")
    @MainActor
    func sendNotifiesAppendedMessage() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-remote-scroll-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let api = FakeRemoteAPI()
        var events: [String] = []
        api.promptHandler = { _, _, _, _, _, _, messageID in
            events.append("prompt")
            return RemotePromptReceipt(
                promptID: messageID,
                userMessageID: messageID,
                status: .running
            )
        }
        let store = RemoteMonitorStore(
            server: server,
            api: api,
            cache: RemoteCache(root: root),
            persistServer: { _ in },
            sleep: { _ in }
        )
        await store.select("s1")

        var appendedID: String?
        await store.send("hi") { id in
            appendedID = id
            events.append("appended")
        }

        #expect(appendedID?.hasPrefix("msg_") == true)
        #expect(store.messages.last?.id == appendedID)
        #expect(store.messages.last?.role == .user)
        #expect(events == ["appended", "prompt"])
    }
}
