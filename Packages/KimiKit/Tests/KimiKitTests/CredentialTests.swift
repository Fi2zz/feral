import Foundation
import Testing
@testable import KimiKit

private final class InMemoryCredentialStore: KimiCredentialStore, @unchecked Sendable {
    private var stored: KimiCredential?

    init(initial: KimiCredential? = nil) {
        self.stored = initial
    }

    func load() throws -> KimiCredential? { stored }
    func save(_ credential: KimiCredential) throws { stored = credential }
    func clear() throws { stored = nil }
}

@Suite("KimiKit 凭证序列化与凭证仓库")
struct CredentialTests {
    @Test("KimiCredential 字段名与默认 JSONEncoder 日期策略和 Feral 钥匙串格式一致")
    func credentialWireCompatibility() throws {
        let expiresAt = Date(timeIntervalSinceReferenceDate: 788_923_200.125)
        let credential = KimiCredential(
            refreshToken: "refresh-token-value",
            accessToken: "access-token-value",
            expiresAt: expiresAt,
            tokenType: "Bearer"
        )
        let data = try JSONEncoder().encode(credential)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["refreshToken"] as? String == "refresh-token-value")
        #expect(object["accessToken"] as? String == "access-token-value")
        #expect(object["tokenType"] as? String == "Bearer")
        #expect(object["refresh_token"] == nil)
        #expect(object["expires_at"] == nil)

        let encodedDateNumber = try JSONDecoder().decode(Double.self, from: JSONEncoder().encode(expiresAt))
        #expect(object["expiresAt"] as? Double == encodedDateNumber)
        #expect(object["expiresAt"] is NSNumber)

        let decoded = try JSONDecoder().decode(KimiCredential.self, from: data)
        #expect(decoded == credential)

        // 模拟 Feral 现有钥匙串里已经存好的 JSON 字符串
        let legacyFixture = Data(#"{"refreshToken":"rt","accessToken":"at","expiresAt":788923200.125,"tokenType":"Bearer"}"#.utf8)
        let legacy = try JSONDecoder().decode(KimiCredential.self, from: legacyFixture)
        #expect(legacy.refreshToken == "rt")
        #expect(legacy.expiresAt == expiresAt)
    }

    @Test("KimiCredential tokenType 可选，缺失时解码为 nil")
    func tokenTypeOptional() throws {
        let credential = KimiCredential(refreshToken: "r", accessToken: "a", expiresAt: Date(timeIntervalSince1970: 0))
        #expect(credential.tokenType == nil)
        let data = try JSONEncoder().encode(credential)
        let decoded = try JSONDecoder().decode(KimiCredential.self, from: data)
        #expect(decoded == credential)
    }

    @Test("内存 fake KimiCredentialStore 的存取清除与默认 Keychain 配置")
    func storeProtocolAndDefaults() throws {
        let store: any KimiCredentialStore = InMemoryCredentialStore()
        #expect(try store.load() == nil)

        let credential = KimiCredential(
            refreshToken: "r1",
            accessToken: "a1",
            expiresAt: Date(timeIntervalSinceReferenceDate: 1000)
        )
        try store.save(credential)
        #expect(try store.load() == credential)

        try store.clear()
        #expect(try store.load() == nil)

        let keychainStore = KeychainKimiCredentialStore()
        #expect(keychainStore.service == "com.fi2zz.feral.kimi-code")
        #expect(keychainStore.account == "credential")

        let custom = KeychainKimiCredentialStore(service: "s", account: "a")
        #expect(custom.service == "s")
        #expect(custom.account == "a")
    }
}
