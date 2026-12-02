import Testing

@testable import Feral

@Suite("聊天流展示规则")
struct TranscriptPresentationTests {
    @Test("搜索阶段不显示正在生成")
    func hiddenWhileSearching() {
        #expect(!TranscriptPresentation.showsTypingIndicator(
            isSending: true, isSearching: true, hasStreamingText: false
        ))
    }

    @Test("生成开始且还没有正文时显示")
    func shownBeforeFirstToken() {
        #expect(TranscriptPresentation.showsTypingIndicator(
            isSending: true, isSearching: false, hasStreamingText: false
        ))
    }

    @Test("已有正文或没在发送时不显示")
    func hiddenOtherwise() {
        #expect(!TranscriptPresentation.showsTypingIndicator(
            isSending: true, isSearching: false, hasStreamingText: true
        ))
        #expect(!TranscriptPresentation.showsTypingIndicator(
            isSending: false, isSearching: false, hasStreamingText: false
        ))
    }
}
