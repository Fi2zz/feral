import Foundation
import Security

/// 自包含钥匙串通用密码封装，格式与 Feral `KeychainStore` 完全一致（UTF-8 数据 + `kSecAttrAccessibleAfterFirstUnlock`）。
public enum KimiKeychain {
    public enum Failure: LocalizedError, Equatable, Sendable {
        case status(OSStatus)

        public var errorDescription: String? {
            switch self {
            case let .status(code): return "钥匙串操作失败（OSStatus \(code)）"
            }
        }
    }

    public static func read(service: String, account: String) throws -> String? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &item)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess else { throw Failure.status(code) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw Failure.status(errSecDecode)
        }
        return value
    }

    /// 写入或覆盖；空字符串视为删除（与 Feral `KeychainStore` 一致）。
    public static func write(_ value: String, service: String, account: String) throws {
        guard !value.isEmpty else {
            try delete(service: service, account: account)
            return
        }
        let query = baseQuery(service: service, account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let code = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        if code == errSecDuplicateItem {
            let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: Data(value.utf8)] as CFDictionary)
            guard update == errSecSuccess else { throw Failure.status(update) }
            return
        }
        guard code == errSecSuccess else { throw Failure.status(code) }
    }

    public static func delete(service: String, account: String) throws {
        let code = SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else {
            throw Failure.status(code)
        }
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// OAuth 凭证；字段名与默认 `JSONEncoder()`/`JSONDecoder()` date 策略必须与 Feral 旧钥匙串数据保持兼容。
public struct KimiCredential: Codable, Equatable, Sendable {
    public var refreshToken: String
    public var accessToken: String
    public var expiresAt: Date
    public var tokenType: String? = nil
    /// 凭证所属区域 rawValue（`mainland` / `global`）；旧钥匙串数据解码为 nil，nil 时编码省略该键以保持旧 JSON 格式兼容。
    public var region: String? = nil

    public init(refreshToken: String, accessToken: String, expiresAt: Date, tokenType: String? = nil, region: String? = nil) {
        self.refreshToken = refreshToken
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.tokenType = tokenType
        self.region = region
    }
}

public protocol KimiCredentialStore: Sendable {
    func load() throws -> KimiCredential?
    func save(_ credential: KimiCredential) throws
    func clear() throws
}

public struct KeychainKimiCredentialStore: KimiCredentialStore {
    public var service: String
    public var account: String

    public init(
        service: String = "com.fi2zz.feral.kimi-code",
        account: String = "credential"
    ) {
        self.service = service
        self.account = account
    }

    public func load() throws -> KimiCredential? {
        guard let raw = try KimiKeychain.read(service: service, account: account),
              let data = raw.data(using: .utf8)
        else { return nil }
        return try JSONDecoder().decode(KimiCredential.self, from: data)
    }

    public func save(_ credential: KimiCredential) throws {
        let data = try JSONEncoder().encode(credential)
        try KimiKeychain.write(
            String(decoding: data, as: UTF8.self),
            service: service,
            account: account
        )
    }

    public func clear() throws {
        try KimiKeychain.delete(service: service, account: account)
    }
}
