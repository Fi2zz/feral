import Foundation

public struct KimiRetryState: Codable, Equatable, Sendable {
    public var attempt: Int
    public var nextAttempt: Int?
    public var maxAttempts: Int?
    public var delayMs: Int?
    public var errorMessage: String?
    public var errorName: String?
    public var errorStatus: Int?

    public init(
        attempt: Int = 0,
        nextAttempt: Int? = nil,
        maxAttempts: Int? = nil,
        delayMs: Int? = nil,
        errorMessage: String? = nil,
        errorName: String? = nil,
        errorStatus: Int? = nil
    ) {
        self.attempt = attempt
        self.nextAttempt = nextAttempt
        self.maxAttempts = maxAttempts
        self.delayMs = delayMs
        self.errorMessage = errorMessage
        self.errorName = errorName
        self.errorStatus = errorStatus
    }

    private enum CodingKeys: String, CodingKey {
        case attempt
        case nextAttempt = "next_attempt"
        case maxAttempts = "max_attempts"
        case delayMs = "delay_ms"
        case error
    }

    private struct ErrorPayload: Codable {
        var name: String?
        var message: String?
        var statusCode: Int?

        private enum CodingKeys: String, CodingKey {
            case name, message
            case statusCode = "status_code"
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var errMessage: String? = try? c.decode(String.self, forKey: .error)
        var errName: String?
        var errStatus: Int?
        if let payload = try? c.decode(ErrorPayload.self, forKey: .error) {
            errMessage = payload.message ?? errMessage
            errName = payload.name
            errStatus = payload.statusCode
        } else {
            errName = nil
            errStatus = nil
        }
        self.init(
            attempt: c.decodeLenientInt(forKey: .attempt) ?? 0,
            nextAttempt: c.decodeLenientInt(forKey: .nextAttempt),
            maxAttempts: c.decodeLenientInt(forKey: .maxAttempts),
            delayMs: c.decodeLenientInt(forKey: .delayMs),
            errorMessage: errMessage,
            errorName: errName,
            errorStatus: errStatus
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(attempt, forKey: .attempt)
        try c.encodeIfPresent(nextAttempt, forKey: .nextAttempt)
        try c.encodeIfPresent(maxAttempts, forKey: .maxAttempts)
        try c.encodeIfPresent(delayMs, forKey: .delayMs)
        if errorMessage != nil || errorName != nil || errorStatus != nil {
            try c.encode(
                ErrorPayload(name: errorName, message: errorMessage, statusCode: errorStatus),
                forKey: .error
            )
        }
    }
}

public struct KimiStepSummary: Codable, Equatable, Sendable {
    public var stepId: String?
    public var index: Int?
    public var status: String?
    public var outcome: String?
    public var finishReason: String?
    public var startedAt: Date?
    public var endedAt: Date?
    public var usage: KimiTokenUsage?

    public init(
        stepId: String? = nil,
        index: Int? = nil,
        status: String? = nil,
        outcome: String? = nil,
        finishReason: String? = nil,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        usage: KimiTokenUsage? = nil
    ) {
        self.stepId = stepId
        self.index = index
        self.status = status
        self.outcome = outcome
        self.finishReason = finishReason
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.usage = usage
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            stepId: c.decodeLenientString(forKey: .stepId),
            index: c.decodeLenientInt(forKey: .index),
            status: c.decodeStrictString(forKey: .status),
            outcome: c.decodeStrictString(forKey: .outcome),
            finishReason: c.decodeStrictString(forKey: .finishReason),
            startedAt: c.decodeLenientDate(forKey: .startedAt),
            endedAt: c.decodeLenientDate(forKey: .endedAt),
            usage: try? c.decode(KimiTokenUsage.self, forKey: .usage)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case stepId = "step_id"
        case index, status, outcome
        case finishReason = "finish_reason"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case usage
    }
}

public struct KimiTurn: Codable, Equatable, Sendable {
    public var turnId: String
    public var ordinal: Int
    public var turnNumber: Int?
    public var kind: String
    public var status: String
    public var outcome: String?
    public var endReason: String?
    public var continuation: String?
    public var error: KimiErrorInfo?
    public var retry: KimiRetryState?
    public var usage: KimiTokenUsage?
    public var promptIds: [String]?
    public var startedAt: Date?
    public var endedAt: Date?
    public var durationMs: Double?
    public var steps: [KimiStepSummary]
    public var items: [KimiItem]

    public init(
        turnId: String = "",
        ordinal: Int = 0,
        turnNumber: Int? = nil,
        kind: String = "agent",
        status: String = "running",
        outcome: String? = nil,
        endReason: String? = nil,
        continuation: String? = nil,
        error: KimiErrorInfo? = nil,
        retry: KimiRetryState? = nil,
        usage: KimiTokenUsage? = nil,
        promptIds: [String]? = nil,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        durationMs: Double? = nil,
        steps: [KimiStepSummary] = [],
        items: [KimiItem] = []
    ) {
        self.turnId = turnId
        self.ordinal = ordinal
        self.turnNumber = turnNumber
        self.kind = kind
        self.status = status
        self.outcome = outcome
        self.endReason = endReason
        self.continuation = continuation
        self.error = error
        self.retry = retry
        self.usage = usage
        self.promptIds = promptIds
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationMs = durationMs
        self.steps = steps
        self.items = items
    }

    private enum CodingKeys: String, CodingKey {
        case turnId = "turn_id"
        case ordinal
        case turnNumber = "turn_number"
        case kind, status, outcome
        case endReason = "end_reason"
        case continuation, error, retry, usage
        case promptIds = "prompt_ids"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case durationMs = "duration_ms"
        case steps, items
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let turnId = c.decodeLenientString(forKey: .turnId) ?? ""
        var items = c.decodeLossyArray(KimiItem.self, forKey: .items)
        if !turnId.isEmpty {
            for index in items.indices where items[index].turnId == nil {
                items[index].turnId = turnId
            }
        }
        self.init(
            turnId: turnId,
            ordinal: c.decodeLenientInt(forKey: .ordinal) ?? 0,
            turnNumber: c.decodeLenientInt(forKey: .turnNumber),
            kind: c.decodeStrictString(forKey: .kind) ?? "agent",
            status: c.decodeStrictString(forKey: .status) ?? "running",
            outcome: c.decodeStrictString(forKey: .outcome),
            endReason: c.decodeStrictString(forKey: .endReason),
            continuation: c.decodeStrictString(forKey: .continuation),
            error: try? c.decode(KimiErrorInfo.self, forKey: .error),
            retry: try? c.decode(KimiRetryState.self, forKey: .retry),
            usage: try? c.decode(KimiTokenUsage.self, forKey: .usage),
            promptIds: c.decodeLenientStringArray(forKey: .promptIds),
            startedAt: c.decodeLenientDate(forKey: .startedAt),
            endedAt: c.decodeLenientDate(forKey: .endedAt),
            durationMs: c.decodeLenientDouble(forKey: .durationMs),
            steps: c.decodeLossyArray(KimiStepSummary.self, forKey: .steps),
            items: items
        )
    }
}
