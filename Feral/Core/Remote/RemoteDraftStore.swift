import Foundation

/// 草稿 scope：已建会话用 `session:<sid>`，未建会话的新建草稿用 `project:<cwd>`。
nonisolated enum RemoteDraftScope {
    static func sessionKey(_ sessionID: String) -> String { "session:\(sessionID)" }
    static func projectKey(_ directory: String) -> String { "project:\(directory)" }
}

nonisolated struct RemoteDraftRecord: Codable, Equatable, Sendable {
    var text: String
    var files: [RemoteFileReference]

    init(text: String = "", files: [RemoteFileReference] = []) {
        self.text = text
        self.files = files
    }

    /// 仅保留已上传完成（fileID 非空）的附件引用，避免跨重启恢复失效临时路径。
    static func sanitized(text: String, files: [RemoteFileReference]) -> RemoteDraftRecord {
        RemoteDraftRecord(
            text: text,
            files: files.filter { file in
                guard let fileID = file.fileID else { return false }
                return !fileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        )
    }
}

/// 本地 JSON 草稿持久化（Application Support/remote_drafts.json）。损坏 JSON 容错为空。
actor RemoteDraftStore {
    static let shared = RemoteDraftStore()

    private let fileURL: URL

    init(directory: URL? = nil) {
        let dir = directory ?? Self.defaultDirectory()
        self.fileURL = dir.appendingPathComponent("remote_drafts.json")
    }

    nonisolated static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Feral", isDirectory: true)
    }

    func load(serverID: String, scopeKey: String) -> RemoteDraftRecord? {
        allDrafts()[Self.compositeKey(serverID: serverID, scopeKey: scopeKey)]
    }

    func save(_ record: RemoteDraftRecord, serverID: String, scopeKey: String) {
        var drafts = allDrafts()
        let clean = RemoteDraftRecord.sanitized(text: record.text, files: record.files)
        if clean.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && clean.files.isEmpty {
            drafts.removeValue(forKey: Self.compositeKey(serverID: serverID, scopeKey: scopeKey))
        } else {
            drafts[Self.compositeKey(serverID: serverID, scopeKey: scopeKey)] = clean
        }
        write(drafts)
    }

    func clear(serverID: String, scopeKey: String) {
        var drafts = allDrafts()
        guard drafts.removeValue(forKey: Self.compositeKey(serverID: serverID, scopeKey: scopeKey)) != nil else {
            return
        }
        write(drafts)
    }

    func clearAll() {
        write([:])
    }

    private static func compositeKey(serverID: String, scopeKey: String) -> String {
        "\(serverID)|\(scopeKey)"
    }

    private func allDrafts() -> [String: RemoteDraftRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [:] }
        return (try? JSONDecoder().decode([String: RemoteDraftRecord].self, from: data)) ?? [:]
    }

    private func write(_ drafts: [String: RemoteDraftRecord]) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(drafts) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
