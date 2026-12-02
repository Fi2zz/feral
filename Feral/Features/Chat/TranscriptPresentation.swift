/// 聊天流里各种提示的显隐规则。
///
/// 拆出来是为了能单测：搜索阶段 `isSending` 已经为真，但这时还轮不到生成中的 spinner。
enum TranscriptPresentation {
    static func showsTypingIndicator(
        isSending: Bool,
        isSearching: Bool,
        hasStreamingText: Bool
    ) -> Bool {
        isSending && !isSearching && !hasStreamingText
    }
}
