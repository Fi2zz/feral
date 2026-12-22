import Foundation

enum VoiceSessionKey: Hashable, Equatable, Sendable {
    case localConversation(UUID)
    case localDraft(UUID)
    case remote(serverID: String, sessionID: String)
}

struct VoiceDeliveryQuery: Equatable, Sendable {
    var text: String
    var boundKey: VoiceSessionKey?
    var currentKey: VoiceSessionKey
    var forEditing = false
    var isSending = false
    var isSearching = false
}

enum VoiceDeliveryResult: Equatable, Sendable {
    case send(String)
    case keepDraft(String)
    case discardAndNotify
}

/// 语音转写交给对话页时的落点：同会话按宿主策略投递，跨会话一律丢弃。
enum VoiceTranscriptDelivery {
    enum Action: Equatable {
        case send
        case keepDraft
    }

    static func action(isSending: Bool, isSearching: Bool) -> Action {
        isSending || isSearching ? .keepDraft : .send
    }

    static func decision(query: VoiceDeliveryQuery) -> VoiceDeliveryResult {
        guard let bound = query.boundKey, bound == query.currentKey else {
            return .discardAndNotify
        }
        if query.forEditing { return .keepDraft(query.text) }
        return action(isSending: query.isSending, isSearching: query.isSearching) == .send
            ? .send(query.text)
            : .keepDraft(query.text)
    }
}
