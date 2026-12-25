import Foundation

public enum VoiceSessionKey: Hashable, Equatable, Sendable {
    case localConversation(UUID)
    case localDraft(UUID)
    case remote(serverID: String, sessionID: String)
}

public struct VoiceDeliveryQuery: Equatable, Sendable {
    public var text: String
    public var boundKey: VoiceSessionKey?
    public var currentKey: VoiceSessionKey
    public var forEditing = false
    public var isSending = false
    public var isSearching = false

    public init(text: String, boundKey: VoiceSessionKey?, currentKey: VoiceSessionKey, forEditing: Bool = false, isSending: Bool = false, isSearching: Bool = false) {
        self.text = text
        self.boundKey = boundKey
        self.currentKey = currentKey
        self.forEditing = forEditing
        self.isSending = isSending
        self.isSearching = isSearching
    }
}

public enum VoiceDeliveryResult: Equatable, Sendable {
    case send(String)
    case keepDraft(String)
    case discardAndNotify
}

/// 语音转写交给对话页时的落点：同会话按宿主策略投递，跨会话一律丢弃。
public enum VoiceTranscriptDelivery {
    public enum Action: Equatable {
        case send
        case keepDraft
    }

    public static func action(isSending: Bool, isSearching: Bool) -> Action {
        isSending || isSearching ? .keepDraft : .send
    }

    public static func decision(query: VoiceDeliveryQuery) -> VoiceDeliveryResult {
        guard let bound = query.boundKey, bound == query.currentKey else {
            return .discardAndNotify
        }
        if query.forEditing { return .keepDraft(query.text) }
        return action(isSending: query.isSending, isSearching: query.isSearching) == .send
            ? .send(query.text)
            : .keepDraft(query.text)
    }
}
