import Foundation

/// 语音转写交给对话页时的落点：空着就直接发；正在生成或搜索就留在草稿里，别把用户说的话吞掉。
enum VoiceTranscriptDelivery {
    enum Action: Equatable {
        case send
        case keepDraft
    }

    static func action(isSending: Bool, isSearching: Bool) -> Action {
        isSending || isSearching ? .keepDraft : .send
    }
}
