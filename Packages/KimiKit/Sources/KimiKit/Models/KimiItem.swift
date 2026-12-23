import Foundation

/// 6 类 transcript item 的统一平铺模型。
///
/// 多态 wire 字段容错策略（手写 `init(from:)`，任何单字段形态差异都不会抛出）：
/// - `error`：String → `errorText`；Object → `errorInfo`；其它形态两者均 nil。
/// - `output`：String → `output`；Object → `notificationOutput`；其它形态两者均 nil。
/// - `source`：原样存入 `sourceRaw: JSONValue?`（`fork_boundary` 为 `.string("btw"/"fork")`，
///   `notification` 为 `.object(["kind":...,"id":...])`），通过 `sourceKindString` / `notificationSource` 读取。
public struct KimiItem: Codable, Equatable, Sendable {
    public var type: String
    public var itemId: String?
    public var turnId: String?
    public var stepIndex: Int?
    public var name: String?
    public var kind: String?
    public var text: String?
    public var createdAt: Date?
    public var startedAt: Date?
    public var endedAt: Date?
    public var durationMs: Double?
    public var outcome: String?
    public var status: String?
    public var errorText: String?
    public var errorInfo: KimiErrorInfo?
    public var input: JSONValue?
    public var inputText: String?
    public var output: String?
    public var stage: String?
    public var display: KimiToolDisplay?
    public var origin: KimiOrigin?
    public var placement: String?
    public var skills: [KimiSkillRef]?
    public var promptIds: [String]?
    public var attachments: [KimiAttachment]?
    public var media: [KimiMedia]?
    public var note: String?
    public var fields: [String: JSONValue]?
    public var taskId: String?
    public var interactionId: String?
    public var agentRefs: [KimiAgentRef]?
    public var debug: KimiItemDebug?
    public var metadata: [String: JSONValue]?
    public var trigger: String?
    public var tokensBefore: Int?
    public var tokensAfter: Int?
    public var compactedCount: Int?
    public var summary: String?
    public var instruction: String?
    public var notificationId: String?
    public var title: String?
    public var body: String?
    public var severity: String?
    public var notificationType: String?
    public var sourceRaw: JSONValue?
    public var notificationOutput: KimiNotificationOutput?
    public var answer: KimiNotificationAnswer?
    /// wire 顶层 `agent_id`（如 notification item 的来源 agent），区别于 `agentRefs`。
    public var agentId: String?

    public init(
        type: String = "",
        itemId: String? = nil,
        turnId: String? = nil,
        stepIndex: Int? = nil,
        name: String? = nil,
        kind: String? = nil,
        text: String? = nil,
        createdAt: Date? = nil,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        durationMs: Double? = nil,
        outcome: String? = nil,
        status: String? = nil,
        errorText: String? = nil,
        errorInfo: KimiErrorInfo? = nil,
        input: JSONValue? = nil,
        inputText: String? = nil,
        output: String? = nil,
        stage: String? = nil,
        display: KimiToolDisplay? = nil,
        origin: KimiOrigin? = nil,
        placement: String? = nil,
        skills: [KimiSkillRef]? = nil,
        promptIds: [String]? = nil,
        attachments: [KimiAttachment]? = nil,
        media: [KimiMedia]? = nil,
        note: String? = nil,
        fields: [String: JSONValue]? = nil,
        taskId: String? = nil,
        interactionId: String? = nil,
        agentRefs: [KimiAgentRef]? = nil,
        debug: KimiItemDebug? = nil,
        metadata: [String: JSONValue]? = nil,
        trigger: String? = nil,
        tokensBefore: Int? = nil,
        tokensAfter: Int? = nil,
        compactedCount: Int? = nil,
        summary: String? = nil,
        instruction: String? = nil,
        notificationId: String? = nil,
        title: String? = nil,
        body: String? = nil,
        severity: String? = nil,
        notificationType: String? = nil,
        sourceRaw: JSONValue? = nil,
        notificationOutput: KimiNotificationOutput? = nil,
        answer: KimiNotificationAnswer? = nil,
        agentId: String? = nil
    ) {
        self.type = type
        self.itemId = itemId
        self.turnId = turnId
        self.stepIndex = stepIndex
        self.name = name
        self.kind = kind
        self.text = text
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationMs = durationMs
        self.outcome = outcome
        self.status = status
        self.errorText = errorText
        self.errorInfo = errorInfo
        self.input = input
        self.inputText = inputText
        self.output = output
        self.stage = stage
        self.display = display
        self.origin = origin
        self.placement = placement
        self.skills = skills
        self.promptIds = promptIds
        self.attachments = attachments
        self.media = media
        self.note = note
        self.fields = fields
        self.taskId = taskId
        self.interactionId = interactionId
        self.agentRefs = agentRefs
        self.debug = debug
        self.metadata = metadata
        self.trigger = trigger
        self.tokensBefore = tokensBefore
        self.tokensAfter = tokensAfter
        self.compactedCount = compactedCount
        self.summary = summary
        self.instruction = instruction
        self.notificationId = notificationId
        self.title = title
        self.body = body
        self.severity = severity
        self.notificationType = notificationType
        self.sourceRaw = sourceRaw
        self.notificationOutput = notificationOutput
        self.answer = answer
        self.agentId = agentId
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case itemId = "item_id"
        case turnId = "turn_id"
        case stepIndex = "step_index"
        case name, kind, text
        case createdAt = "created_at"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case durationMs = "duration_ms"
        case outcome, status, error, input
        case inputText = "input_text"
        case output, stage, display, origin, placement, skills
        case promptIds = "prompt_ids"
        case attachments, media, note, fields
        case taskId = "task_id"
        case interactionId = "interaction_id"
        case agentRefs = "agent_refs"
        case debug, metadata, trigger
        case tokensBefore = "tokens_before"
        case tokensAfter = "tokens_after"
        case compactedCount = "compacted_count"
        case summary, instruction
        case notificationId = "notification_id"
        case title, body, severity
        case notificationType = "notification_type"
        case source, answer
        case agentId = "agent_id"
    }

    public init(from decoder: any Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.init()
            return
        }
        self.init(
            type: c.decodeStrictString(forKey: .type) ?? "",
            itemId: c.decodeLenientString(forKey: .itemId),
            turnId: c.decodeLenientString(forKey: .turnId),
            stepIndex: c.decodeLenientInt(forKey: .stepIndex),
            name: c.decodeStrictString(forKey: .name),
            kind: c.decodeStrictString(forKey: .kind),
            text: c.decodeStrictString(forKey: .text),
            createdAt: c.decodeLenientDate(forKey: .createdAt),
            startedAt: c.decodeLenientDate(forKey: .startedAt),
            endedAt: c.decodeLenientDate(forKey: .endedAt),
            durationMs: c.decodeLenientDouble(forKey: .durationMs),
            outcome: c.decodeStrictString(forKey: .outcome),
            status: c.decodeStrictString(forKey: .status),
            errorText: try? c.decode(String.self, forKey: .error),
            errorInfo: nil,
            input: c.decodeLenientJSON(forKey: .input),
            inputText: c.decodeStrictString(forKey: .inputText),
            output: try? c.decode(String.self, forKey: .output),
            stage: c.decodeStrictString(forKey: .stage),
            display: try? c.decode(KimiToolDisplay.self, forKey: .display),
            origin: try? c.decode(KimiOrigin.self, forKey: .origin),
            placement: c.decodeStrictString(forKey: .placement),
            skills: c.decodeLenientArray(KimiSkillRef.self, forKey: .skills),
            promptIds: c.decodeLenientStringArray(forKey: .promptIds),
            attachments: c.decodeLenientArray(KimiAttachment.self, forKey: .attachments),
            media: c.decodeLenientArray(KimiMedia.self, forKey: .media),
            note: c.decodeStrictString(forKey: .note),
            fields: try? c.decode([String: JSONValue].self, forKey: .fields),
            taskId: c.decodeStrictString(forKey: .taskId),
            interactionId: c.decodeStrictString(forKey: .interactionId),
            agentRefs: c.decodeLenientArray(KimiAgentRef.self, forKey: .agentRefs),
            debug: try? c.decode(KimiItemDebug.self, forKey: .debug),
            metadata: try? c.decode([String: JSONValue].self, forKey: .metadata),
            trigger: c.decodeStrictString(forKey: .trigger),
            tokensBefore: c.decodeLenientInt(forKey: .tokensBefore),
            tokensAfter: c.decodeLenientInt(forKey: .tokensAfter),
            compactedCount: c.decodeLenientInt(forKey: .compactedCount),
            summary: c.decodeStrictString(forKey: .summary),
            instruction: c.decodeStrictString(forKey: .instruction),
            notificationId: c.decodeStrictString(forKey: .notificationId),
            title: c.decodeStrictString(forKey: .title),
            body: c.decodeStrictString(forKey: .body),
            severity: c.decodeStrictString(forKey: .severity),
            notificationType: c.decodeStrictString(forKey: .notificationType),
            sourceRaw: c.decodeLenientJSON(forKey: .source),
            notificationOutput: nil,
            answer: try? c.decode(KimiNotificationAnswer.self, forKey: .answer),
            agentId: c.decodeLenientString(forKey: .agentId)
        )

        if self.errorText == nil {
            self.errorInfo = try? c.decode(KimiErrorInfo.self, forKey: .error)
        }
        if self.output == nil {
            self.notificationOutput = try? c.decode(KimiNotificationOutput.self, forKey: .output)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(itemId, forKey: .itemId)
        try c.encodeIfPresent(turnId, forKey: .turnId)
        try c.encodeIfPresent(stepIndex, forKey: .stepIndex)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(startedAt, forKey: .startedAt)
        try c.encodeIfPresent(endedAt, forKey: .endedAt)
        try c.encodeIfPresent(durationMs, forKey: .durationMs)
        try c.encodeIfPresent(outcome, forKey: .outcome)
        try c.encodeIfPresent(status, forKey: .status)
        if let errorInfo {
            try c.encode(errorInfo, forKey: .error)
        } else {
            try c.encodeIfPresent(errorText, forKey: .error)
        }
        try c.encodeIfPresent(input, forKey: .input)
        try c.encodeIfPresent(inputText, forKey: .inputText)
        if let notificationOutput {
            try c.encode(notificationOutput, forKey: .output)
        } else {
            try c.encodeIfPresent(output, forKey: .output)
        }
        try c.encodeIfPresent(stage, forKey: .stage)
        try c.encodeIfPresent(display, forKey: .display)
        try c.encodeIfPresent(origin, forKey: .origin)
        try c.encodeIfPresent(placement, forKey: .placement)
        try c.encodeIfPresent(skills, forKey: .skills)
        try c.encodeIfPresent(promptIds, forKey: .promptIds)
        try c.encodeIfPresent(attachments, forKey: .attachments)
        try c.encodeIfPresent(media, forKey: .media)
        try c.encodeIfPresent(note, forKey: .note)
        try c.encodeIfPresent(fields, forKey: .fields)
        try c.encodeIfPresent(taskId, forKey: .taskId)
        try c.encodeIfPresent(interactionId, forKey: .interactionId)
        try c.encodeIfPresent(agentRefs, forKey: .agentRefs)
        try c.encodeIfPresent(debug, forKey: .debug)
        try c.encodeIfPresent(metadata, forKey: .metadata)
        try c.encodeIfPresent(trigger, forKey: .trigger)
        try c.encodeIfPresent(tokensBefore, forKey: .tokensBefore)
        try c.encodeIfPresent(tokensAfter, forKey: .tokensAfter)
        try c.encodeIfPresent(compactedCount, forKey: .compactedCount)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encodeIfPresent(instruction, forKey: .instruction)
        try c.encodeIfPresent(notificationId, forKey: .notificationId)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(body, forKey: .body)
        try c.encodeIfPresent(severity, forKey: .severity)
        try c.encodeIfPresent(notificationType, forKey: .notificationType)
        try c.encodeIfPresent(sourceRaw, forKey: .source)
        try c.encodeIfPresent(answer, forKey: .answer)
        try c.encodeIfPresent(agentId, forKey: .agentId)
    }

    /// `errorText` 或 `errorInfo.message` 的合并便利属性。
    public var errorMessage: String? {
        errorText ?? errorInfo?.message
    }

    /// `source` 为字符串时的原始值（如 `fork_boundary` 的 `"btw"` / `"fork"`）。
    public var sourceString: String? {
        sourceRaw?.stringValue
    }

    /// `source` 字符串本身，或 `source` 对象的 `kind`。
    public var sourceKindString: String? {
        sourceRaw?.stringValue ?? sourceRaw?["kind"]?.stringValue
    }

    /// notification `source.kind`（非对象 source 时 nil）。
    public var notificationSourceKind: String? {
        sourceRaw?["kind"]?.stringValue
    }

    public var notificationSource: KimiNotificationSource? {
        guard let kind = sourceRaw?["kind"]?.stringValue else { return nil }
        return KimiNotificationSource(kind: kind, id: sourceRaw?["id"]?.stringValue)
    }
}
