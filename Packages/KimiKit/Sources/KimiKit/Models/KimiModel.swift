import Foundation

public struct KimiModel: Codable, Equatable, Sendable {
    public var provider: String
    /// 完整模型 alias（传给 `agent_config.model` 用它，不要拼 `provider/model`）。
    public var model: String
    public var displayName: String?
    public var maxContextSize: Int?
    public var capabilities: [String]?
    public var supportEfforts: [String]?
    public var defaultEffort: String?

    public init(
        provider: String = "",
        model: String = "",
        displayName: String? = nil,
        maxContextSize: Int? = nil,
        capabilities: [String]? = nil,
        supportEfforts: [String]? = nil,
        defaultEffort: String? = nil
    ) {
        self.provider = provider
        self.model = model
        self.displayName = displayName
        self.maxContextSize = maxContextSize
        self.capabilities = capabilities
        self.supportEfforts = supportEfforts
        self.defaultEffort = defaultEffort
    }

    /// 思考档位（§9.3）：`always_thinking` 不含 `off`；`thinking` 为 `off` + `supportEfforts`；其余空数组。
    public var thinkingSegments: [String] {
        let caps = capabilities ?? []
        let efforts = (supportEfforts ?? []).filter { $0 != "off" }
        if caps.contains("always_thinking") {
            return efforts
        }
        if caps.contains("thinking") {
            return ["off"] + efforts
        }
        return []
    }

    /// 默认档：`defaultEffort` ?? `supportEfforts` 中间档 ?? `"off"`。
    public var defaultThinkingSegment: String? {
        if let defaultEffort, !defaultEffort.isEmpty {
            return defaultEffort
        }
        let efforts = (supportEfforts ?? []).filter { $0 != "off" }
        if !efforts.isEmpty {
            return efforts[efforts.count / 2]
        }
        return "off"
    }

    public var supportsEffortSwitching: Bool {
        !thinkingSegments.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case provider, model
        case displayName = "display_name"
        case maxContextSize = "max_context_size"
        case capabilities
        case supportEfforts = "support_efforts"
        case defaultEffort = "default_effort"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            provider: c.decodeStrictString(forKey: .provider) ?? "",
            model: c.decodeStrictString(forKey: .model) ?? "",
            displayName: c.decodeStrictString(forKey: .displayName),
            maxContextSize: c.decodeLenientInt(forKey: .maxContextSize),
            capabilities: try? c.decode([String].self, forKey: .capabilities),
            supportEfforts: try? c.decode([String].self, forKey: .supportEfforts),
            defaultEffort: c.decodeStrictString(forKey: .defaultEffort)
        )
    }
}
