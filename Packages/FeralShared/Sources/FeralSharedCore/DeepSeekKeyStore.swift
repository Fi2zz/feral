import Foundation

/// DeepSeek Key 的存取门面。语音识别、语音播报和智能搜索共用这一条钥匙串记录，
/// 与对话提供商的凭据是两套独立记录，各存各的钥匙串条目。
///
/// 这里刻意另起 service，换对话提供商或清对话凭据都不会影响语音和搜索。
public enum DeepSeekKeyStore {
    // service/account 沿用早期 ASR 时期的命名，避免升级后已保存的 Key 失效。
    static let service = "com.fi2zz.feral.asr"
    static let account = "DEEPSEEK_ASR_API_KEY"

    public static func isSaved() -> Bool {
        savedKey() != nil
    }

    public static func savedKey() -> String? {
        guard let key = try? KeychainStore.read(service: service, account: account),
              !key.isEmpty else { return nil }
        return key
    }

    public static func fingerprint() -> String? {
        savedKey().map(KeychainStore.fingerprint)
    }

    public static func save(_ value: String) throws {
        try KeychainStore.write(
            value.trimmingCharacters(in: .whitespacesAndNewlines),
            service: service,
            account: account
        )
    }

    public static func clear() throws {
        try KeychainStore.delete(service: service, account: account)
    }
}
