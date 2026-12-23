import Foundation

public struct KimiGoal: Codable, Equatable, Sendable {
    public var objective: String
    public var status: String
    public var completionCriterion: String?
    public var turnsUsed: Int
    public var tokensUsed: Int
    public var wallClockMs: Int

    public init(
        objective: String = "",
        status: String = "",
        completionCriterion: String? = nil,
        turnsUsed: Int = 0,
        tokensUsed: Int = 0,
        wallClockMs: Int = 0
    ) {
        self.objective = objective
        self.status = status
        self.completionCriterion = completionCriterion
        self.turnsUsed = turnsUsed
        self.tokensUsed = tokensUsed
        self.wallClockMs = wallClockMs
    }

    public var statusText: String {
        switch status {
        case "active": return "进行中"
        case "paused": return "已暂停"
        case "blocked": return "已阻塞"
        case "complete": return "已完成"
        default: return status
        }
    }

    private enum CodingKeys: String, CodingKey {
        case objective, status
        case completionCriterion = "completion_criterion"
        case turnsUsed = "turns_used"
        case tokensUsed = "tokens_used"
        case wallClockMs = "wall_clock_ms"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            objective: c.decodeStrictString(forKey: .objective) ?? "",
            status: c.decodeStrictString(forKey: .status) ?? "",
            completionCriterion: c.decodeStrictString(forKey: .completionCriterion),
            turnsUsed: c.decodeLenientInt(forKey: .turnsUsed) ?? 0,
            tokensUsed: c.decodeLenientInt(forKey: .tokensUsed) ?? 0,
            wallClockMs: c.decodeLenientInt(forKey: .wallClockMs) ?? 0
        )
    }
}
