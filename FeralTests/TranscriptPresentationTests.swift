import Testing

@testable import Feral

@Suite("聊天流展示规则")
struct TranscriptPresentationTests {
    @Test("搜索阶段不显示 loading")
    func hiddenWhileSearching() {
        #expect(!TranscriptPresentation.showsLoadingIndicator(
            isSending: true,
            isSearching: true,
            hasStreamingText: false,
            hasStreamingReasoning: false,
            hasSearchResults: false
        ))
    }

    @Test("生成开始、还没有任何新内容时显示 loading")
    func shownBeforeFirstContent() {
        #expect(TranscriptPresentation.showsLoadingIndicator(
            isSending: true,
            isSearching: false,
            hasStreamingText: false,
            hasStreamingReasoning: false,
            hasSearchResults: false
        ))
    }

    @Test("正文到达后不显示 loading")
    func hiddenAfterText() {
        #expect(!TranscriptPresentation.showsLoadingIndicator(
            isSending: true,
            isSearching: false,
            hasStreamingText: true,
            hasStreamingReasoning: false,
            hasSearchResults: false
        ))
    }

    @Test("思考到达后不显示 loading")
    func hiddenAfterReasoning() {
        #expect(!TranscriptPresentation.showsLoadingIndicator(
            isSending: true,
            isSearching: false,
            hasStreamingText: false,
            hasStreamingReasoning: true,
            hasSearchResults: false
        ))
    }

    @Test("搜索结果出现后不显示 loading")
    func hiddenAfterSearchResults() {
        #expect(!TranscriptPresentation.showsLoadingIndicator(
            isSending: true,
            isSearching: false,
            hasStreamingText: false,
            hasStreamingReasoning: false,
            hasSearchResults: true
        ))
    }

    @Test("没在发送时不显示 loading")
    func hiddenWhenIdle() {
        #expect(!TranscriptPresentation.showsLoadingIndicator(
            isSending: false,
            isSearching: false,
            hasStreamingText: false,
            hasStreamingReasoning: false,
            hasSearchResults: false
        ))
    }
}
