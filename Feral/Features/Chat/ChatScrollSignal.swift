import Foundation

/// 本地聊天内容的滚动指纹。流式增量只改 buffer、不改 `messages`，
/// 所以两个 buffer 必须参与相等性，否则首帧之后不再跟随。
struct ChatScrollSignal: Equatable {
    var messageCount: Int
    var lastMessageID: UUID?
    var streamingText: String
    var streamingReasoning: String
    var isSending: Bool
}
