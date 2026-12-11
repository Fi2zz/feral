import Foundation

/// 聊天页「语音播报」开关的持久化：开启后每轮回答自动朗读。
enum SpeechSettings {
    static let defaultsKey = "feral.chat.speech.enabled"

    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? false
    }

    static func save(enabled: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }
}
