import Foundation

public struct KimiContextGroup: Codable, Equatable, Sendable {
    public var role: String
    public var count: Int
    public var tokens: Int

    public init(role: String = "", count: Int = 0, tokens: Int = 0) {
        self.role = role
        self.count = count
        self.tokens = tokens
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            role: c.decodeStrictString(forKey: .role) ?? "",
            count: c.decodeLenientInt(forKey: .count) ?? 0,
            tokens: c.decodeLenientInt(forKey: .tokens) ?? 0
        )
    }

    private enum CodingKeys: String, CodingKey {
        case role, count, tokens
    }
}

/// `/context/summary` 模型：兼容 wire 的嵌套 `tokens: {used, max}` 与扁平 `tokens_used`/`tokens_max`。
public struct KimiContextSummary: Codable, Equatable, Sendable {
    public var tokensUsed: Int
    public var tokensMax: Int?
    public var model: String?
    public var groups: [KimiContextGroup]

    public init(
        tokensUsed: Int = 0,
        tokensMax: Int? = nil,
        model: String? = nil,
        groups: [KimiContextGroup] = []
    ) {
        self.tokensUsed = tokensUsed
        self.tokensMax = tokensMax
        self.model = model
        self.groups = groups
    }

    private enum CodingKeys: String, CodingKey {
        case tokens, model, groups
        case tokensUsed = "tokens_used"
        case tokensMax = "tokens_max"
        case contextTokens = "context_tokens"
        case maxContextTokens = "max_context_tokens"
    }

    private struct TokensPayload: Codable {
        var used: Int
        var max: Int?
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tokensObject = c.decodeLenientJSON(forKey: .tokens)
        self.init(
            tokensUsed: tokensObject?["used"]?.intValue
                ?? c.decodeLenientInt(forKey: .tokensUsed)
                ?? c.decodeLenientInt(forKey: .contextTokens)
                ?? 0,
            tokensMax: tokensObject?["max"]?.intValue
                ?? c.decodeLenientInt(forKey: .tokensMax)
                ?? c.decodeLenientInt(forKey: .maxContextTokens),
            model: c.decodeStrictString(forKey: .model),
            groups: c.decodeLossyArray(KimiContextGroup.self, forKey: .groups)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(TokensPayload(used: tokensUsed, max: tokensMax), forKey: .tokens)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encode(groups, forKey: .groups)
    }
}

public struct KimiContextItemSummary: Codable, Equatable, Sendable {
    public var id: String
    public var role: String
    public var segment: String?
    public var name: String?
    public var preview: String
    public var tokens: Int
    public var hasMedia: Bool
    public var sequence: Int?

    public init(
        id: String = "",
        role: String = "",
        segment: String? = nil,
        name: String? = nil,
        preview: String = "",
        tokens: Int = 0,
        hasMedia: Bool = false,
        sequence: Int? = nil
    ) {
        self.id = id
        self.role = role
        self.segment = segment
        self.name = name
        self.preview = preview
        self.tokens = tokens
        self.hasMedia = hasMedia
        self.sequence = sequence
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: c.decodeLenientString(forKey: .id) ?? "",
            role: c.decodeStrictString(forKey: .role) ?? "",
            segment: c.decodeStrictString(forKey: .segment),
            name: c.decodeStrictString(forKey: .name),
            preview: c.decodeStrictString(forKey: .preview) ?? "",
            tokens: c.decodeLenientInt(forKey: .tokens) ?? 0,
            hasMedia: c.decodeLenientBool(forKey: .hasMedia) ?? false,
            sequence: c.decodeLenientInt(forKey: .sequence)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, segment, name, preview, tokens
        case hasMedia = "has_media"
        case sequence
    }
}

public struct KimiContextPart: Codable, Equatable, Sendable {
    public var kind: String
    public var text: String?
    public var name: String?
    public var tokens: Int?
    public var data: JSONValue?

    public init(
        kind: String = "",
        text: String? = nil,
        name: String? = nil,
        tokens: Int? = nil,
        data: JSONValue? = nil
    ) {
        self.kind = kind
        self.text = text
        self.name = name
        self.tokens = tokens
        self.data = data
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            text: c.decodeStrictString(forKey: .text),
            name: c.decodeStrictString(forKey: .name),
            tokens: c.decodeLenientInt(forKey: .tokens),
            data: c.decodeLenientJSON(forKey: .data)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case kind, text, name, tokens, data
    }
}

public struct KimiContextItemDetail: Codable, Equatable, Sendable {
    public var parts: [KimiContextPart]
    public var id: String?
    public var role: String?
    public var segment: String?
    public var name: String?
    public var tokens: Int?
    public var hasMedia: Bool?
    public var raw: JSONValue?
    public var sequence: Int?

    public init(
        parts: [KimiContextPart] = [],
        id: String? = nil,
        role: String? = nil,
        segment: String? = nil,
        name: String? = nil,
        tokens: Int? = nil,
        hasMedia: Bool? = nil,
        raw: JSONValue? = nil,
        sequence: Int? = nil
    ) {
        self.parts = parts
        self.id = id
        self.role = role
        self.segment = segment
        self.name = name
        self.tokens = tokens
        self.hasMedia = hasMedia
        self.raw = raw
        self.sequence = sequence
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            parts: c.decodeLossyArray(KimiContextPart.self, forKey: .parts),
            id: c.decodeLenientString(forKey: .id),
            role: c.decodeStrictString(forKey: .role),
            segment: c.decodeStrictString(forKey: .segment),
            name: c.decodeStrictString(forKey: .name),
            tokens: c.decodeLenientInt(forKey: .tokens),
            hasMedia: c.decodeLenientBool(forKey: .hasMedia),
            raw: c.decodeLenientJSON(forKey: .raw),
            sequence: c.decodeLenientInt(forKey: .sequence)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case parts, id, role, segment, name, tokens
        case hasMedia = "has_media"
        case raw, sequence
    }
}
