import Foundation

public struct KimiTokenUsage: Codable, Equatable, Sendable {
    public var inputOther: Double
    public var output: Double
    public var inputCacheRead: Double
    public var inputCacheCreation: Double

    public init(
        inputOther: Double = 0,
        output: Double = 0,
        inputCacheRead: Double = 0,
        inputCacheCreation: Double = 0
    ) {
        self.inputOther = inputOther
        self.output = output
        self.inputCacheRead = inputCacheRead
        self.inputCacheCreation = inputCacheCreation
    }

    public var totalInput: Double {
        inputOther + inputCacheRead + inputCacheCreation
    }

    public var cacheHitRatio: Double? {
        totalInput > 0 ? inputCacheRead / totalInput : nil
    }

    public var totalTokens: Double {
        totalInput + output
    }

    private enum CodingKeys: String, CodingKey {
        case inputOther = "input_other"
        case output
        case inputCacheRead = "input_cache_read"
        case inputCacheCreation = "input_cache_creation"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            inputOther: c.decodeLenientDouble(forKey: .inputOther) ?? 0,
            output: c.decodeLenientDouble(forKey: .output) ?? 0,
            inputCacheRead: c.decodeLenientDouble(forKey: .inputCacheRead) ?? 0,
            inputCacheCreation: c.decodeLenientDouble(forKey: .inputCacheCreation) ?? 0
        )
    }
}
