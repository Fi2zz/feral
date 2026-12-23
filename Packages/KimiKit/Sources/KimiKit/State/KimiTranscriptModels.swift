import Foundation
import UniformTypeIdentifiers

/// 附件 / 媒体 MIME 推断：显式 `mediaType` → `data:` URL 头 → `UTType` 扩展名 → `kind` 兜底。
public enum KimiAttachmentMIME {
    public static func infer(
        kind: String,
        name: String? = nil,
        explicit: String? = nil,
        url: String? = nil
    ) -> String {
        if let explicit, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicit
        }
        if let url, url.hasPrefix("data:"), let mime = dataURLMIMEType(url), !mime.isEmpty {
            return mime
        }
        if let name {
            let ext = (name as NSString).pathExtension.lowercased()
            if !ext.isEmpty, let preferred = UTType(filenameExtension: ext)?.preferredMIMEType {
                return preferred
            }
        }
        if let url, !url.hasPrefix("data:") {
            let rawExt = URL(string: url)?.pathExtension ?? (url as NSString).pathExtension
            let ext = rawExt.lowercased()
            if !ext.isEmpty, let preferred = UTType(filenameExtension: ext)?.preferredMIMEType {
                return preferred
            }
        }
        switch kind.lowercased() {
        case "image": return "image/jpeg"
        case "video": return "video/mp4"
        case "audio": return "audio/mpeg"
        default: return "application/octet-stream"
        }
    }

    public static func dataURLMIMEType(_ url: String) -> String? {
        guard url.hasPrefix("data:") else { return nil }
        let afterPrefix = url.dropFirst(5)
        let end = afterPrefix.firstIndex(where: { $0 == ";" || $0 == "," }) ?? afterPrefix.endIndex
        let mime = String(afterPrefix[..<end])
        return mime.isEmpty ? nil : mime
    }

    /// 从 `data:...;base64,<payload>` 提取 base64 payload 字符串；非 base64 data URL 或非 data URL 返回 nil。
    public static func base64Payload(fromDataURL url: String?) -> String? {
        guard let url, url.hasPrefix("data:"),
              let comma = url.firstIndex(of: ",")
        else { return nil }
        let header = url[url.startIndex..<comma]
        guard header.lowercased().contains(";base64") else { return nil }
        return String(url[url.index(after: comma)...])
    }

    public static func decodeBase64Payload(_ raw: String?) -> Data? {
        guard var payload = raw, !payload.isEmpty else { return nil }
        if payload.hasPrefix("data:") {
            guard let extracted = base64Payload(fromDataURL: payload) else { return nil }
            payload = extracted
        }
        guard !payload.isEmpty else { return nil }
        return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
    }
}

public struct KimiToolMediaItem: Sendable, Equatable, Codable {
    public var kind: String
    public var fileID: String?
    public var url: String?
    public var mediaType: String?
    public var dataURLPayload: String?

    public init(
        kind: String = "",
        fileID: String? = nil,
        url: String? = nil,
        mediaType: String? = nil,
        dataURLPayload: String? = nil
    ) {
        self.kind = kind
        self.fileID = fileID
        self.url = url
        self.mediaType = mediaType ?? KimiAttachmentMIME.dataURLMIMEType(url ?? "")
        self.dataURLPayload = dataURLPayload ?? KimiAttachmentMIME.base64Payload(fromDataURL: url)
    }

    public var decodedBase64Data: Data? {
        KimiAttachmentMIME.decodeBase64Payload(dataURLPayload)
            ?? KimiAttachmentMIME.decodeBase64Payload(KimiAttachmentMIME.base64Payload(fromDataURL: url))
    }

    public init(from media: KimiMedia) {
        self.init(kind: media.kind, fileID: media.fileId, url: media.url, mediaType: media.mediaType)
    }
}

public struct KimiFileAttachmentRef: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var fileID: String?
    public var path: String?
    public var mime: String
    public var size: Int64?
    /// `video` / `audio` / `file`。
    public var kind: String

    public init(
        id: String? = nil,
        name: String,
        fileID: String? = nil,
        path: String? = nil,
        mime: String? = nil,
        size: Int64? = nil,
        kind: String = "file"
    ) {
        self.id = id ?? fileID ?? path ?? name
        self.name = name
        self.fileID = fileID
        self.path = path
        self.mime = mime ?? KimiAttachmentMIME.infer(kind: kind, name: name)
        self.size = size
        self.kind = kind
    }
}

public struct KimiSubagentReference: Sendable, Equatable, Codable {
    public var agentId: String
    public var role: String?
    public var swarmIndex: Int?
    public var taskId: String?
    public var title: String?

    public init(
        agentId: String,
        role: String? = nil,
        swarmIndex: Int? = nil,
        taskId: String? = nil,
        title: String? = nil
    ) {
        self.agentId = agentId
        self.role = role
        self.swarmIndex = swarmIndex
        self.taskId = taskId
        self.title = title
    }
}

public struct KimiToolViewModel: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// 统一语义：`running` / `awaiting_approval` / `succeeded` / `failed` / `interrupted`。
    public var status: String
    /// 仅 `failed` 为 true（`interrupted` 用 `status == "interrupted"` / `isFailed` 区分，显示「已中断」）。
    public var isError: Bool
    public var inputJSONText: String?
    public var inputSummary: String
    public var shortTitle: String?
    public var detailPrompt: String?
    public var command: String?
    public var commandCWD: String?
    public var writeContent: String?
    public var beforeText: String?
    public var afterText: String?
    public var diffText: String?
    public var outputText: String?
    public var errorText: String?
    public var note: String?
    public var media: [KimiToolMediaItem]
    public var fieldsJSON: String?
    public var mcpOAuthURL: String?
    public var taskID: String?
    public var interactionID: String?
    public var displayKind: String?
    public var todoItems: [KimiTodoItem]?
    public var skillName: String?
    public var skillArgs: String?
    public var notifyUserTitle: String?
    public var notifyUserMessage: String?
    public var planMarkdown: String?
    public var planOptions: [KimiPlanOption]?
    public var planReviewState: String?
    public var planReviewSelectedOption: String?
    public var planReviewFeedback: String?
    public var goalObjective: String?
    public var goalCompletionCriterion: String?
    public var cronJobs: [KimiCronJob]?
    public var subagentRefs: [KimiSubagentReference]
    public var durationMs: Double?
    /// 原始 `item.stage`（`input` / `awaiting_approval` / `executing` 等）。
    public var stage: String?
    /// 相关文件路径列表（展示用）。
    public var files: [String]
    /// 本工具修改的文件路径列表（只读工具为空）。
    public var changedFiles: [String]
    public var subagentSessionIDs: [String]
    public var subagentItemSummaries: [String]

    public init(
        id: String,
        name: String = "",
        status: String = "running",
        isError: Bool = false,
        inputJSONText: String? = nil,
        inputSummary: String = "",
        shortTitle: String? = nil,
        detailPrompt: String? = nil,
        command: String? = nil,
        commandCWD: String? = nil,
        writeContent: String? = nil,
        beforeText: String? = nil,
        afterText: String? = nil,
        diffText: String? = nil,
        outputText: String? = nil,
        errorText: String? = nil,
        note: String? = nil,
        media: [KimiToolMediaItem] = [],
        fieldsJSON: String? = nil,
        mcpOAuthURL: String? = nil,
        taskID: String? = nil,
        interactionID: String? = nil,
        displayKind: String? = nil,
        todoItems: [KimiTodoItem]? = nil,
        skillName: String? = nil,
        skillArgs: String? = nil,
        notifyUserTitle: String? = nil,
        notifyUserMessage: String? = nil,
        planMarkdown: String? = nil,
        planOptions: [KimiPlanOption]? = nil,
        planReviewState: String? = nil,
        planReviewSelectedOption: String? = nil,
        planReviewFeedback: String? = nil,
        goalObjective: String? = nil,
        goalCompletionCriterion: String? = nil,
        cronJobs: [KimiCronJob]? = nil,
        subagentRefs: [KimiSubagentReference] = [],
        durationMs: Double? = nil,
        stage: String? = nil,
        files: [String] = [],
        changedFiles: [String] = [],
        subagentSessionIDs: [String] = [],
        subagentItemSummaries: [String] = []
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.isError = isError
        self.inputJSONText = inputJSONText
        self.inputSummary = inputSummary
        self.shortTitle = shortTitle
        self.detailPrompt = detailPrompt
        self.command = command
        self.commandCWD = commandCWD
        self.writeContent = writeContent
        self.beforeText = beforeText
        self.afterText = afterText
        self.diffText = diffText
        self.outputText = outputText
        self.errorText = errorText
        self.note = note
        self.media = media
        self.fieldsJSON = fieldsJSON
        self.mcpOAuthURL = mcpOAuthURL
        self.taskID = taskID
        self.interactionID = interactionID
        self.displayKind = displayKind
        self.todoItems = todoItems
        self.skillName = skillName
        self.skillArgs = skillArgs
        self.notifyUserTitle = notifyUserTitle
        self.notifyUserMessage = notifyUserMessage
        self.planMarkdown = planMarkdown
        self.planOptions = planOptions
        self.planReviewState = planReviewState
        self.planReviewSelectedOption = planReviewSelectedOption
        self.planReviewFeedback = planReviewFeedback
        self.goalObjective = goalObjective
        self.goalCompletionCriterion = goalCompletionCriterion
        self.cronJobs = cronJobs
        self.subagentRefs = subagentRefs
        self.durationMs = durationMs
        self.stage = stage
        self.files = files
        self.changedFiles = changedFiles
        self.subagentSessionIDs = subagentSessionIDs
        self.subagentItemSummaries = subagentItemSummaries
    }

    /// `failed` 或 `interrupted`（都不是成功绿勾）。
    public var isFailed: Bool {
        status == "failed" || status == "interrupted"
    }

    public var subagentSessionID: String? {
        subagentSessionIDs.first
    }
}

public struct KimiMessage: Sendable, Equatable, Identifiable {
    public var id: String
    public var turnID: String
    public var turnNumber: Int?
    public var ordinal: Int
    /// `"user"` / `"assistant"` / `"system"` / `"error"`。
    public var role: String
    public var text: String
    public var reasoning: [String]
    public var reasoningDurationMs: Double?
    public var modelName: String?
    public var usage: KimiTokenUsage?
    public var createdAt: Date?
    public var isStreaming: Bool
    public var outcome: String?
    public var endReason: String?
    public var badges: [String]
    public var skillBadge: String?
    public var toolCalls: [KimiToolViewModel]
    public var attachments: [KimiAttachment]
    public var media: [KimiToolMediaItem]
    public var attachmentFiles: [KimiFileAttachmentRef]
    public var itemIDs: [String]
    public var kindHint: String?
    public var severity: String?
    public var previewText: String?
    public var summaryMarkdown: String?
    public var isFailed: Bool
    public var canUndo: Bool
    /// NotifyUser 进展卡标题 / notification 标题。
    public var progressTitle: String?
    public var promptIDs: [String]
    public var continuation: String?
    public var durationMs: Double?
    public var answerText: String?
    /// 该消息所在块完成时间：`turn.status == "ended"` 时保证非 nil
    /// （`turn.endedAt` → 块内 item 最大 `endedAt` → turn 最大 item `endedAt` → `turn.startedAt` → `createdAt` → epoch 兜底）；running turn 为 nil。
    public var completedAt: Date?
    /// 块级流式标记（不改变 `isStreaming` 原有语义）：turn running 且块内仍有未闭合 item 时为 true。
    public var isBlockStreaming: Bool

    public init(
        id: String,
        turnID: String,
        turnNumber: Int? = nil,
        ordinal: Int,
        role: String,
        text: String,
        reasoning: [String] = [],
        reasoningDurationMs: Double? = nil,
        modelName: String? = nil,
        usage: KimiTokenUsage? = nil,
        createdAt: Date? = nil,
        isStreaming: Bool = false,
        outcome: String? = nil,
        endReason: String? = nil,
        badges: [String] = [],
        skillBadge: String? = nil,
        toolCalls: [KimiToolViewModel] = [],
        attachments: [KimiAttachment] = [],
        media: [KimiToolMediaItem] = [],
        attachmentFiles: [KimiFileAttachmentRef] = [],
        itemIDs: [String] = [],
        kindHint: String? = "normal",
        severity: String? = nil,
        previewText: String? = nil,
        summaryMarkdown: String? = nil,
        isFailed: Bool = false,
        canUndo: Bool = false,
        progressTitle: String? = nil,
        promptIDs: [String] = [],
        continuation: String? = nil,
        durationMs: Double? = nil,
        answerText: String? = nil,
        completedAt: Date? = nil,
        isBlockStreaming: Bool = false
    ) {
        self.id = id
        self.turnID = turnID
        self.turnNumber = turnNumber
        self.ordinal = ordinal
        self.role = role
        self.text = text
        self.reasoning = reasoning
        self.reasoningDurationMs = reasoningDurationMs
        self.modelName = modelName
        self.usage = usage
        self.createdAt = createdAt
        self.isStreaming = isStreaming
        self.outcome = outcome
        self.endReason = endReason
        self.badges = badges
        self.skillBadge = skillBadge
        self.toolCalls = toolCalls
        self.attachments = attachments
        self.media = media
        self.attachmentFiles = attachmentFiles
        self.itemIDs = itemIDs
        self.kindHint = kindHint
        self.severity = severity
        self.previewText = previewText
        self.summaryMarkdown = summaryMarkdown
        self.isFailed = isFailed
        self.canUndo = canUndo
        self.progressTitle = progressTitle
        self.promptIDs = promptIDs
        self.continuation = continuation
        self.durationMs = durationMs
        self.answerText = answerText
        self.completedAt = completedAt
        self.isBlockStreaming = isBlockStreaming
    }

    /// Undo 菜单直接使用的 `turn_id`（等于 `turnID`）。
    public var turnTurnIDForAction: String { turnID }
}
