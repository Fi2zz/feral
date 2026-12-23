import Foundation

nonisolated struct PromptHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var text: String
    var sessionID: String
    var sessionTitle: String?
    var date: Date

    init(
        id: UUID = UUID(),
        text: String,
        sessionID: String,
        sessionTitle: String? = nil,
        date: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.sessionID = sessionID
        self.sessionTitle = sessionTitle
        self.date = date
    }
}

/// Prompt 历史本地 JSON 存储：每 server 最近 100 条 / 2MB 上限，相邻去重，排除 `/` 命令与空文本。
actor PromptHistoryStore {
    static let shared = PromptHistoryStore()
    static let maxEntriesPerServer = 100
    static let maxBytes = 2 * 1_024 * 1_024

    private let fileURL: URL
    private let maxEntries: Int
    private let maxBytes: Int

    init(
        directory: URL? = nil,
        maxEntries: Int = PromptHistoryStore.maxEntriesPerServer,
        maxBytes: Int = PromptHistoryStore.maxBytes
    ) {
        let dir = directory ?? Self.defaultDirectory()
        self.fileURL = dir.appendingPathComponent("prompt_history.json")
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1, maxBytes)
    }

    nonisolated static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Feral", isDirectory: true)
    }

    static func normalizedText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else { return nil }
        return trimmed
    }

    nonisolated static func append(
        _ entry: PromptHistoryEntry,
        to entries: [PromptHistoryEntry],
        maxEntries: Int,
        maxBytes: Int
    ) -> [PromptHistoryEntry] {
        var next = entries
        if next.first?.text == entry.text {
            return next
        }
        next.insert(entry, at: 0)
        if next.count > maxEntries {
            next = Array(next.prefix(maxEntries))
        }
        let encoder = JSONEncoder()
        while next.count > 1, (try? encoder.encode(next))?.count ?? 0 > maxBytes {
            next.removeLast()
        }
        return next
    }

    func entries(serverID: String) -> [PromptHistoryEntry] {
        allHistory()[serverID] ?? []
    }

    func record(
        serverID: String,
        sessionID: String,
        sessionTitle: String?,
        text: String,
        date: Date = Date()
    ) {
        guard let clean = Self.normalizedText(text) else { return }
        var history = allHistory()
        let existing = history[serverID] ?? []
        let entry = PromptHistoryEntry(
            text: clean, sessionID: sessionID, sessionTitle: sessionTitle, date: date
        )
        let updated = Self.append(
            entry, to: existing, maxEntries: maxEntries, maxBytes: maxBytes
        )
        guard updated != existing else { return }
        history[serverID] = updated
        write(history)
    }

    func filtered(serverID: String, sessionID: String?, query: String) -> [PromptHistoryEntry] {
        let all = entries(serverID: serverID)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.filter { entry in
            if let sessionID, entry.sessionID != sessionID { return false }
            if trimmedQuery.isEmpty { return true }
            return entry.text.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private func allHistory() -> [String: [PromptHistoryEntry]] {
        guard let data = try? Data(contentsOf: fileURL) else { return [:] }
        return (try? JSONDecoder().decode([String: [PromptHistoryEntry]].self, from: data)) ?? [:]
    }

    private func write(_ history: [String: [PromptHistoryEntry]]) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(history) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
