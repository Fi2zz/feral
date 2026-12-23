import Foundation

/// `GET /api/v1/meta` 响应模型。
public struct KimiMeta: Codable, Equatable, Sendable {
    public var product: String? = nil
    public var serverVersion: String? = nil
    public var kimiAgentProtocolVersion: String? = nil
    public var capabilities: KimiCapabilities? = nil
    public var experimentalFlags: [String: Bool]? = nil
    public var homeDir: String? = nil

    public init(
        product: String? = nil,
        serverVersion: String? = nil,
        kimiAgentProtocolVersion: String? = nil,
        capabilities: KimiCapabilities? = nil,
        experimentalFlags: [String: Bool]? = nil,
        homeDir: String? = nil
    ) {
        self.product = product
        self.serverVersion = serverVersion
        self.kimiAgentProtocolVersion = kimiAgentProtocolVersion
        self.capabilities = capabilities
        self.experimentalFlags = experimentalFlags
        self.homeDir = homeDir
    }

    /// 兼容别名；注意 KAP 协议版本 2.7–2.11 恒为 `"1.0.0"`，不能用于特性门控。
    public var protocolVersion: String? {
        kimiAgentProtocolVersion
    }

    public var gates: KimiGates {
        KimiGates(meta: self)
    }

    private enum CodingKeys: String, CodingKey {
        case product
        case serverVersion = "server_version"
        case kimiAgentProtocolVersion = "kimi_agent_protocol_version"
        case capabilities
        case experimentalFlags = "experimental_flags"
        case homeDir = "home_dir"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            product: c.decodeStrictString(forKey: .product),
            serverVersion: c.decodeStrictString(forKey: .serverVersion),
            kimiAgentProtocolVersion: c.decodeStrictString(forKey: .kimiAgentProtocolVersion),
            capabilities: try? c.decode(KimiCapabilities.self, forKey: .capabilities),
            experimentalFlags: try? c.decode([String: Bool].self, forKey: .experimentalFlags),
            homeDir: c.decodeStrictString(forKey: .homeDir)
        )
    }
}
