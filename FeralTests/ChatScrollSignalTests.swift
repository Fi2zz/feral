import Foundation
import Testing

@testable import Feral

@Suite("聊天滚动指纹")
struct ChatScrollSignalTests {
    /// 固定 id：`base()` 每次返回不同 UUID 时，相等性测试会失去意义。
    private let messageID = UUID()

    private func base() -> ChatScrollSignal {
        ChatScrollSignal(
            messageCount: 3,
            lastMessageID: messageID,
            streamingText: "第一段",
            streamingReasoning: "想法",
            isSending: true
        )
    }

    @Test("流式正文变化会改变指纹")
    func streamingTextChanges() {
        var next = base()
        next.streamingText += "，第二段"

        #expect(next != base())
    }

    @Test("流式思考变化会改变指纹")
    func streamingReasoningChanges() {
        var next = base()
        next.streamingReasoning += "更多"

        #expect(next != base())
    }

    @Test("发送状态变化会改变指纹")
    func sendingChanges() {
        var next = base()
        next.isSending.toggle()

        #expect(next != base())
    }

    @Test("新消息数量变化会改变指纹")
    func messageCountChanges() {
        var next = base()
        next.messageCount += 1

        #expect(next != base())
    }

    @Test("末条消息 id 变化会改变指纹")
    func lastMessageIDChanges() {
        var next = base()
        next.lastMessageID = UUID()

        #expect(next != base())
    }

    @Test("相同内容指纹相等")
    func identicalSignalsMatch() {
        #expect(base() == base())
    }
}
