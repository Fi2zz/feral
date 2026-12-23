import Foundation
import KimiKit

/// 阶段 4：独立的远程展示缓存与 outbox。只写 Application Support，
/// 不进 SwiftData、不进本地搜索；token 不在这里。
nonisolated enum RemoteOutboxState: String, Codable, Sendable {
    case pending
    case uncertain
    case conflict
    case attachmentExpired
}

nonisolated enum RemoteSubmissionMode: String, Codable, Sendable {
    case put
    case post
}

nonisolated struct RemoteOutboxItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var sessionID: String
    var text: String
    var delivery: RemoteDelivery?
    var images: [RemoteImage] = []
    var files: [RemoteFileReference] = []
    var directory: String = ""
    var state: RemoteOutboxState = .pending
    var lastError: String? = nil
    var autoAttemptCount: Int = 0
    var nextRetryAt: Date? = nil
    var submissionMode: RemoteSubmissionMode? = nil
    var contentData: Data? = nil
    var attemptedSubmission: Bool = false
    var bodyDigest: String? = nil
    /// 最近一次失败的业务码（如 `40931` 会话被占用），供 UI 展示「接管并重发」。
    var lastErrorCode: Int? = nil
    /// 带参数技能发送：与 prompt 一起提交并随 outbox 持久化/重放。
    var skills: [KimiSkillRef] = []
    /// prompt `metadata`（例如 `feral_file_paths`），旧 JSON 缺失时 nil。
    var metadata: [String: KimiKit.JSONValue]? = nil

    init(
        id: String, sessionID: String, text: String,
        delivery: RemoteDelivery?, images: [RemoteImage] = [],
        files: [RemoteFileReference] = [], directory: String = "",
        state: RemoteOutboxState = .pending, submissionMode: RemoteSubmissionMode? = nil,
        contentData: Data? = nil, lastErrorCode: Int? = nil,
        skills: [KimiSkillRef] = [], metadata: [String: KimiKit.JSONValue]? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.text = text
        self.delivery = delivery
        self.images = images
        self.files = files
        self.directory = directory
        self.state = state
        self.submissionMode = submissionMode
        self.contentData = contentData
        self.lastErrorCode = lastErrorCode
        self.skills = skills
        self.metadata = metadata
    }

    private enum CodingKeys: String, CodingKey {
        case id, sessionID, text, delivery, images, files, directory, state, lastError
        case autoAttemptCount, nextRetryAt, submissionMode, contentData
        case attemptedSubmission, bodyDigest, lastErrorCode, skills, metadata
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        text = try container.decode(String.self, forKey: .text)
        delivery = try container.decodeIfPresent(RemoteDelivery.self, forKey: .delivery)
        images = try container.decodeIfPresent([RemoteImage].self, forKey: .images) ?? []
        files = try container.decodeIfPresent([RemoteFileReference].self, forKey: .files) ?? []
        directory = try container.decodeIfPresent(String.self, forKey: .directory) ?? ""
        state = try container.decodeIfPresent(RemoteOutboxState.self, forKey: .state) ?? .pending
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        autoAttemptCount = try container.decodeIfPresent(Int.self, forKey: .autoAttemptCount) ?? 0
        nextRetryAt = try container.decodeIfPresent(Date.self, forKey: .nextRetryAt)
        submissionMode = try container.decodeIfPresent(RemoteSubmissionMode.self, forKey: .submissionMode)
        contentData = try container.decodeIfPresent(Data.self, forKey: .contentData)
        attemptedSubmission = try container.decodeIfPresent(Bool.self, forKey: .attemptedSubmission) ?? false
        bodyDigest = try container.decodeIfPresent(String.self, forKey: .bodyDigest)
        lastErrorCode = try container.decodeIfPresent(Int.self, forKey: .lastErrorCode)
        skills = try container.decodeIfPresent([KimiSkillRef].self, forKey: .skills) ?? []
        metadata = try container.decodeIfPresent(
            [String: KimiKit.JSONValue].self, forKey: .metadata
        )
    }
}

nonisolated struct RemoteCachedTool: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var status: String
    var input: String?
    var output: String?
    var diff: String?
    var files: [String]
    var subagentSessionID: String? = nil
    var subagentAgent: String? = nil
    var subagentDescription: String? = nil
    var subagentSessionIDs: [String] = []
    var subagentItemSummaries: [String] = []
    var changedFiles: [String] = []
    var errorText: String? = nil
    var stage: String? = nil
    var media: [KimiToolMediaItem] = []
    var note: String? = nil
    var mcpOAuthURL: String? = nil
    var displayKind: String? = nil
    var writeContent: String? = nil
    var skillName: String? = nil
    var skillArgs: String? = nil
    var todoItems: [KimiTodoItem]? = nil
    var planMarkdown: String? = nil
    var planReviewState: String? = nil
    var progressTitle: String? = nil
    var fieldsJSON: String? = nil
    var isInterrupted: Bool = false
    var beforeText: String? = nil
    var afterText: String? = nil

    private enum CodingKeys: String, CodingKey {
        case id, name, status, input, output, diff, files
        case subagentSessionID, subagentAgent, subagentDescription
        case subagentSessionIDs, subagentItemSummaries, changedFiles
        case errorText, stage, media, note, mcpOAuthURL, displayKind
        case writeContent, skillName, skillArgs, todoItems
        case planMarkdown, planReviewState, progressTitle, fieldsJSON
        case isInterrupted, beforeText, afterText
    }

    init(
        id: String, name: String, status: String, input: String?, output: String?,
        diff: String?, files: [String], subagentSessionID: String? = nil,
        subagentAgent: String? = nil, subagentDescription: String? = nil,
        subagentSessionIDs: [String] = [], subagentItemSummaries: [String] = [],
        changedFiles: [String] = [], errorText: String? = nil, stage: String? = nil,
        media: [KimiToolMediaItem] = [], note: String? = nil,
        mcpOAuthURL: String? = nil, displayKind: String? = nil,
        writeContent: String? = nil, skillName: String? = nil, skillArgs: String? = nil,
        todoItems: [KimiTodoItem]? = nil, planMarkdown: String? = nil,
        planReviewState: String? = nil, progressTitle: String? = nil,
        fieldsJSON: String? = nil, isInterrupted: Bool = false,
        beforeText: String? = nil, afterText: String? = nil
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.input = input
        self.output = output
        self.diff = diff
        self.files = files
        self.subagentSessionID = subagentSessionID
        self.subagentAgent = subagentAgent
        self.subagentDescription = subagentDescription
        self.subagentSessionIDs = subagentSessionIDs
        self.subagentItemSummaries = subagentItemSummaries
        self.changedFiles = changedFiles
        self.errorText = errorText
        self.stage = stage
        self.media = media
        self.note = note
        self.mcpOAuthURL = mcpOAuthURL
        self.displayKind = displayKind
        self.writeContent = writeContent
        self.skillName = skillName
        self.skillArgs = skillArgs
        self.todoItems = todoItems
        self.planMarkdown = planMarkdown
        self.planReviewState = planReviewState
        self.progressTitle = progressTitle
        self.fieldsJSON = fieldsJSON
        self.isInterrupted = isInterrupted
        self.beforeText = beforeText
        self.afterText = afterText
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        status = try container.decode(String.self, forKey: .status)
        input = try container.decodeIfPresent(String.self, forKey: .input)
        output = try container.decodeIfPresent(String.self, forKey: .output)
        diff = try container.decodeIfPresent(String.self, forKey: .diff)
        files = try container.decodeIfPresent([String].self, forKey: .files) ?? []
        subagentSessionID = try container.decodeIfPresent(String.self, forKey: .subagentSessionID)
        subagentAgent = try container.decodeIfPresent(String.self, forKey: .subagentAgent)
        subagentDescription = try container.decodeIfPresent(String.self, forKey: .subagentDescription)
        subagentSessionIDs = try container.decodeIfPresent([String].self, forKey: .subagentSessionIDs) ?? []
        subagentItemSummaries = try container.decodeIfPresent([String].self, forKey: .subagentItemSummaries) ?? []
        changedFiles = try container.decodeIfPresent([String].self, forKey: .changedFiles) ?? []
        errorText = try container.decodeIfPresent(String.self, forKey: .errorText)
        stage = try container.decodeIfPresent(String.self, forKey: .stage)
        media = try container.decodeIfPresent([KimiToolMediaItem].self, forKey: .media) ?? []
        note = try container.decodeIfPresent(String.self, forKey: .note)
        mcpOAuthURL = try container.decodeIfPresent(String.self, forKey: .mcpOAuthURL)
        displayKind = try container.decodeIfPresent(String.self, forKey: .displayKind)
        writeContent = try container.decodeIfPresent(String.self, forKey: .writeContent)
        skillName = try container.decodeIfPresent(String.self, forKey: .skillName)
        skillArgs = try container.decodeIfPresent(String.self, forKey: .skillArgs)
        todoItems = try container.decodeIfPresent([KimiTodoItem].self, forKey: .todoItems)
        planMarkdown = try container.decodeIfPresent(String.self, forKey: .planMarkdown)
        planReviewState = try container.decodeIfPresent(String.self, forKey: .planReviewState)
        progressTitle = try container.decodeIfPresent(String.self, forKey: .progressTitle)
        fieldsJSON = try container.decodeIfPresent(String.self, forKey: .fieldsJSON)
        isInterrupted = try container.decodeIfPresent(Bool.self, forKey: .isInterrupted) ?? false
        beforeText = try container.decodeIfPresent(String.self, forKey: .beforeText)
        afterText = try container.decodeIfPresent(String.self, forKey: .afterText)
    }
}

nonisolated struct RemoteCachedMessage: Codable, Equatable, Sendable {
    var id: String
    var role: String
    var text: String
    var reasoning: String
    var tools: [RemoteCachedTool]
    var status: String = "sent"
    var statusMessage: String? = nil
    var images: [RemoteImage] = []
    var files: [RemoteFileReference] = []
    var promptIDs: [String] = []
    var modelProviderID: String? = nil
    var modelID: String? = nil
    var modelCatalogID: String? = nil
    var modelVariant: String? = nil
    var agent: String? = nil
    var durationMilliseconds: Int64? = nil
    var createdMilliseconds: Double? = nil
    var completedMilliseconds: Double? = nil
    var sourceTurnID: String? = nil
    var turnNumber: Int? = nil
    var ordinal: Int? = nil
    var kindHint: String? = nil
    var badges: [String] = []
    var skillBadge: String? = nil
    var progressTitle: String? = nil
    var severity: String? = nil
    var previewText: String? = nil
    var summaryMarkdown: String? = nil
    var tokenUsageText: String? = nil
    var canUndo: Bool = false
    var reasoningDurationMilliseconds: Int64? = nil

    private enum CodingKeys: String, CodingKey {
        case id, role, text, reasoning, tools, status, statusMessage
        case images, files, promptIDs
        case modelProviderID, modelID, modelCatalogID, modelVariant
        case agent, durationMilliseconds, createdMilliseconds, completedMilliseconds
        case sourceTurnID, turnNumber, ordinal, kindHint, badges, skillBadge
        case progressTitle, severity, previewText, summaryMarkdown, tokenUsageText, canUndo
        case reasoningDurationMilliseconds
    }

    init(_ message: RemoteMessage) {
        id = message.id
        role = message.role.rawValue
        text = message.text
        reasoning = message.reasoning
        tools = message.tools.map {
            RemoteCachedTool(
                id: $0.id, name: $0.name, status: $0.status.rawValue,
                input: $0.input, output: $0.output, diff: $0.diff, files: $0.files,
                subagentSessionID: $0.subagentSessionID,
                subagentAgent: $0.subagentAgent,
                subagentDescription: $0.subagentDescription,
                subagentSessionIDs: $0.subagentSessionIDs,
                subagentItemSummaries: $0.subagentItemSummaries,
                changedFiles: $0.changedFiles,
                errorText: $0.errorText,
                stage: $0.stage,
                media: $0.media,
                note: $0.note,
                mcpOAuthURL: $0.mcpOAuthURL,
                displayKind: $0.displayKind,
                writeContent: $0.writeContent,
                skillName: $0.skillName,
                skillArgs: $0.skillArgs,
                todoItems: $0.todoItems,
                planMarkdown: $0.planMarkdown,
                planReviewState: $0.planReviewState,
                progressTitle: $0.progressTitle,
                fieldsJSON: $0.fieldsJSON,
                isInterrupted: $0.isInterrupted,
                beforeText: $0.beforeText,
                afterText: $0.afterText
            )
        }
        switch message.status {
        case .sending:
            status = "sending"
            statusMessage = nil
        case .sent:
            status = "sent"
            statusMessage = nil
        case let .failed(reason):
            status = "failed"
            statusMessage = reason
        }
        images = message.images
        files = message.files
        promptIDs = message.promptIDs
        modelProviderID = message.model?.providerID
        modelID = message.model?.modelID
        modelCatalogID = message.model?.catalogID
        modelVariant = message.model?.variant
        agent = message.agent
        durationMilliseconds = message.durationMilliseconds
        createdMilliseconds = message.createdMilliseconds
        completedMilliseconds = message.completedMilliseconds
        sourceTurnID = message.sourceTurnID
        turnNumber = message.turnNumber
        ordinal = message.ordinal
        kindHint = message.kindHint
        badges = message.badges
        skillBadge = message.skillBadge
        progressTitle = message.progressTitle
        severity = message.severity
        previewText = message.previewText
        summaryMarkdown = message.summaryMarkdown
        tokenUsageText = message.tokenUsageText
        canUndo = message.canUndo
        reasoningDurationMilliseconds = message.reasoningDurationMilliseconds
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        role = try container.decode(String.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        reasoning = try container.decode(String.self, forKey: .reasoning)
        tools = try container.decode([RemoteCachedTool].self, forKey: .tools)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "sent"
        statusMessage = try container.decodeIfPresent(String.self, forKey: .statusMessage)
        images = try container.decodeIfPresent([RemoteImage].self, forKey: .images) ?? []
        files = try container.decodeIfPresent([RemoteFileReference].self, forKey: .files) ?? []
        promptIDs = try container.decodeIfPresent([String].self, forKey: .promptIDs) ?? []
        modelProviderID = try container.decodeIfPresent(String.self, forKey: .modelProviderID)
        modelID = try container.decodeIfPresent(String.self, forKey: .modelID)
        modelCatalogID = try container.decodeIfPresent(String.self, forKey: .modelCatalogID)
        modelVariant = try container.decodeIfPresent(String.self, forKey: .modelVariant)
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        durationMilliseconds = try container.decodeIfPresent(Int64.self, forKey: .durationMilliseconds)
        createdMilliseconds = try container.decodeIfPresent(Double.self, forKey: .createdMilliseconds)
        completedMilliseconds = try container.decodeIfPresent(Double.self, forKey: .completedMilliseconds)
        sourceTurnID = try container.decodeIfPresent(String.self, forKey: .sourceTurnID)
        turnNumber = try container.decodeIfPresent(Int.self, forKey: .turnNumber)
        ordinal = try container.decodeIfPresent(Int.self, forKey: .ordinal)
        kindHint = try container.decodeIfPresent(String.self, forKey: .kindHint)
        badges = try container.decodeIfPresent([String].self, forKey: .badges) ?? []
        skillBadge = try container.decodeIfPresent(String.self, forKey: .skillBadge)
        progressTitle = try container.decodeIfPresent(String.self, forKey: .progressTitle)
        severity = try container.decodeIfPresent(String.self, forKey: .severity)
        previewText = try container.decodeIfPresent(String.self, forKey: .previewText)
        summaryMarkdown = try container.decodeIfPresent(String.self, forKey: .summaryMarkdown)
        tokenUsageText = try container.decodeIfPresent(String.self, forKey: .tokenUsageText)
        canUndo = try container.decodeIfPresent(Bool.self, forKey: .canUndo) ?? false
        reasoningDurationMilliseconds = try container.decodeIfPresent(
            Int64.self, forKey: .reasoningDurationMilliseconds
        )
    }

    var message: RemoteMessage {
        let decodedStatus: RemoteMessageStatus
        switch status {
        case "sending": decodedStatus = .sending
        case "failed": decodedStatus = .failed(statusMessage ?? "")
        default: decodedStatus = .sent
        }
        let decodedModel: RemoteMessageModel? = modelID.map {
            RemoteMessageModel(
                providerID: modelProviderID, modelID: $0,
                catalogID: modelCatalogID, variant: modelVariant
            )
        }
        return RemoteMessage(
            id: id,
            role: RemoteRole(rawValue: role) ?? .assistant,
            text: text,
            reasoning: reasoning,
            tools: tools.map {
                RemoteTool(
                    id: $0.id, name: $0.name,
                    status: RemoteTool.Status(rawValue: $0.status) ?? .succeeded,
                    input: $0.input, output: $0.output, diff: $0.diff, files: $0.files,
                    subagentSessionID: $0.subagentSessionID,
                    subagentAgent: $0.subagentAgent,
                    subagentDescription: $0.subagentDescription,
                    subagentSessionIDs: $0.subagentSessionIDs,
                    subagentItemSummaries: $0.subagentItemSummaries,
                    changedFiles: $0.changedFiles,
                    errorText: $0.errorText,
                    stage: $0.stage,
                    media: $0.media,
                    note: $0.note,
                    mcpOAuthURL: $0.mcpOAuthURL,
                    displayKind: $0.displayKind,
                    writeContent: $0.writeContent,
                    skillName: $0.skillName,
                    skillArgs: $0.skillArgs,
                    todoItems: $0.todoItems,
                    planMarkdown: $0.planMarkdown,
                    planReviewState: $0.planReviewState,
                    progressTitle: $0.progressTitle,
                    fieldsJSON: $0.fieldsJSON,
                    isInterrupted: $0.isInterrupted,
                    beforeText: $0.beforeText,
                    afterText: $0.afterText
                )
            },
            status: decodedStatus,
            images: images,
            files: files,
            model: decodedModel,
            agent: agent,
            durationMilliseconds: durationMilliseconds,
            createdMilliseconds: createdMilliseconds,
            completedMilliseconds: completedMilliseconds,
            promptIDs: promptIDs,
            sourceTurnID: sourceTurnID,
            turnNumber: turnNumber,
            ordinal: ordinal,
            kindHint: kindHint,
            badges: badges,
            skillBadge: skillBadge,
            progressTitle: progressTitle,
            severity: severity,
            previewText: previewText,
            summaryMarkdown: summaryMarkdown,
            tokenUsageText: tokenUsageText,
            canUndo: canUndo,
            reasoningDurationMilliseconds: reasoningDurationMilliseconds
        )
    }
}

nonisolated struct RemoteCache: Sendable {
    /// 单台电脑缓存目录的默认上限：超出后按修改时间淘汰最旧的展示缓存。
    static let defaultSizeLimit = 100 * 1024 * 1024

    static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("RemoteCache", isDirectory: true)
    }

    let root: URL
    let sizeLimit: Int

    init(serverID: String, sizeLimit: Int = RemoteCache.defaultSizeLimit) {
        self.init(root: Self.defaultRoot.appendingPathComponent(serverID, isDirectory: true), sizeLimit: sizeLimit)
    }

    init(root: URL, sizeLimit: Int = RemoteCache.defaultSizeLimit) {
        self.root = root
        self.sizeLimit = sizeLimit
    }

    func loadSessions() -> [RemoteSession]? { read("sessions.json") }
    func saveSessions(_ sessions: [RemoteSession]) { write(sessions, "sessions.json") }

    /// 模型目录按电脑缓存：会话页第一帧就能解析出显示名，不用等网络。
    func loadModels() -> [RemoteModelInfo]? { read("models.json") }
    func saveModels(_ models: [RemoteModelInfo]) { write(models, "models.json") }

    func loadMessages(sessionID: String) -> [RemoteCachedMessage]? {
        read("messages-\(safe(sessionID)).json")
    }
    func saveMessages(_ messages: [RemoteMessage], sessionID: String) {
        let capped = Array(messages.suffix(100))
        write(capped.map(RemoteCachedMessage.init), "messages-\(safe(sessionID)).json")
        prune()
    }

    func loadInbox(sessionID: String) -> [RemoteInboxItem]? {
        read("inbox-\(safe(sessionID)).json")
    }
    func saveInbox(_ items: [RemoteInboxItem], sessionID: String) {
        write(items, "inbox-\(safe(sessionID)).json")
    }

    func loadOutbox() -> [RemoteOutboxItem] { read("outbox.json") ?? [] }
    func saveOutbox(_ items: [RemoteOutboxItem]) {
        write(items, "outbox.json")
    }

    func clear() {
        try? FileManager.default.removeItem(at: root)
    }

    /// 清掉展示缓存，保留 outbox：里面是还没发出去的消息。
    func clearCache() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return
        }
        for file in files where file.lastPathComponent != "outbox.json" {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// 清掉每台电脑的展示缓存；根目录不存在时什么也不做。
    static func clearAllCaches(root: URL = RemoteCache.defaultRoot) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return }
        for entry in entries where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            RemoteCache(root: entry).clearCache()
        }
    }

    private func safe(_ value: String) -> String {
        value.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
    }

    /// 先按数量保留最近 20 个会话的消息缓存，再按总大小淘汰最旧的。
    /// 只淘汰展示缓存（`messages-*.json`）；outbox 是待发送内容，inbox 可能有未读，都不动。
    func prune(maxMessageFiles: Int = 20) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        ) else { return }
        let messageFiles = files
            .filter { $0.lastPathComponent.hasPrefix("messages-") }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
        for file in messageFiles.dropFirst(maxMessageFiles) {
            try? FileManager.default.removeItem(at: file)
        }

        var total = Self.totalSize(root: root)
        guard total > sizeLimit else { return }
        // 保留的文件里从最旧的开始删，删到上限以内为止。
        for file in messageFiles.prefix(maxMessageFiles).reversed() {
            guard total > sizeLimit else { break }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
    }

    /// 目录总字节数；不存在或不可读时记 0。
    static func totalSize(root: URL = RemoteCache.defaultRoot) -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                total += values?.fileSize ?? 0
            }
        }
        return total
    }

    private func read<T: Decodable>(_ name: String) -> T? {
        let url = root.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, _ name: String) {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(value)
            try data.write(to: root.appendingPathComponent(name), options: .atomic)
        } catch {
            // 缓存失败不影响远程功能。
        }
    }
}
