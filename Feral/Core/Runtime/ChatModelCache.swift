import Foundation

/// Chat 模型目录的磁盘缓存：模型列表、拉取时间和 ETag。
nonisolated struct ChatModelCache: Sendable {
    struct Stored: Codable, Equatable, Sendable {
        var models: [ChatModel]
        var fetchedAt: Date
        var etag: String?
    }

    static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ChatModels", isDirectory: true)
    }

    let root: URL

    init(root: URL = Self.defaultRoot) {
        self.root = root
    }

    func load() -> Stored? {
        let url = root.appendingPathComponent("catalog.json")
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              !stored.models.isEmpty
        else { return nil }
        return stored
    }

    func save(_ stored: Stored) {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(stored)
            try data.write(to: root.appendingPathComponent("catalog.json"), options: .atomic)
        } catch {
            // 缓存失败不影响聊天。
        }
    }
}
