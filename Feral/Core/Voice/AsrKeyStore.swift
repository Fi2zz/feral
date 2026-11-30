import Foundation

/// DeepSeek 语音识别 Key 的存取门面。ASR 与对话是两把独立的 Key，各存各的钥匙串条目。
///
/// 对话用的 DeepSeek Key 在 `com.fi2zz.feral.deepseek`；这里刻意另起 service，
/// 换对话提供商或清对话 Key 都不会影响语音输入。
enum AsrKeyStore {
    static let service = "com.fi2zz.feral.asr"
    static let account = "DEEPSEEK_ASR_API_KEY"

    static func isSaved() -> Bool {
        savedKey() != nil
    }

    static func savedKey() -> String? {
        guard let key = try? KeychainStore.read(service: service, account: account),
              !key.isEmpty else { return nil }
        return key
    }

    static func fingerprint() -> String? {
        savedKey().map(KeychainStore.fingerprint)
    }

    static func save(_ value: String) throws {
        try KeychainStore.write(
            value.trimmingCharacters(in: .whitespacesAndNewlines),
            service: service,
            account: account
        )
    }

    static func clear() throws {
        try KeychainStore.delete(service: service, account: account)
    }
}
