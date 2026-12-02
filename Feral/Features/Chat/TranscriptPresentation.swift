/// 聊天流里各种提示的显隐规则。
///
/// 拆出来是为了能单测：搜索阶段 `isSending` 已经为真，但这时还轮不到生成中的 spinner；
/// 一旦有了正文、思考或搜索结果，占位就该让位给真实内容。
enum TranscriptPresentation {
    static func showsLoadingIndicator(
        isSending: Bool,
        isSearching: Bool,
        hasStreamingText: Bool,
        hasStreamingReasoning: Bool,
        hasSearchResults: Bool
    ) -> Bool {
        isSending
            && !isSearching
            && !hasStreamingText
            && !hasStreamingReasoning
            && !hasSearchResults
    }
}
