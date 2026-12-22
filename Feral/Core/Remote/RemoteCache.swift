import Foundation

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

    init(
        id: String, sessionID: String, text: String,
        delivery: RemoteDelivery?, images: [RemoteImage] = [],
        files: [RemoteFileReference] = [], directory: String = "",
        state: RemoteOutboxState = .pending, submissionMode: RemoteSubmissionMode? = nil,
        contentData: Data? = nil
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
    }

    private enum CodingKeys: String, CodingKey {
        case id, sessionID, text, delivery, images, files, directory, state, lastError
        case autoAttemptCount, nextRetryAt, submissionMode, contentData
        case attemptedSubmission, bodyDigest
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
    var changedFiles: [String] = []

    private enum CodingKeys: String, CodingKey {
        case id, name, status, input, output, diff, files
        case subagentSessionID, subagentAgent, subagentDescription
        case changedFiles
    }

    init(
        id: String, name: String, status: String, input: String?, output: String?,
        diff: String?, files: [String], subagentSessionID: String? = nil,
        subagentAgent: String? = nil, subagentDescription: String? = nil,
        changedFiles: [String] = []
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
        self.changedFiles = changedFiles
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
        changedFiles = try container.decodeIfPresent([String].self, forKey: .changedFiles) ?? []
    }
}

nonisolated struct RemoteCachedMessage: Codable, Equatable, Sendable {
    var id: String
    var role: String
    var text: String
    var reasoning: String
    var tools: [RemoteCachedTool]
    var files: [RemoteFileReference]

    private enum CodingKeys: String, CodingKey {
        case id, role, text, reasoning, tools, files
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
                changedFiles: $0.changedFiles
            )
        }
        files = message.files
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        role = try container.decode(String.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        reasoning = try container.decode(String.self, forKey: .reasoning)
        tools = try container.decode([RemoteCachedTool].self, forKey: .tools)
        files = try container.decodeIfPresent([RemoteFileReference].self, forKey: .files) ?? []
    }

    var message: RemoteMessage {
        RemoteMessage(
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
                    changedFiles: $0.changedFiles
                )
            },
            files: files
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
