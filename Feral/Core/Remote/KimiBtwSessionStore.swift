import Foundation

/// 一条未关闭的 Kimi `:btw` 旁路会话记录（`agentID` 为纯 btw agent id，不含 `root::` 前缀）。
nonisolated struct KimiBtwHandle: Codable, Equatable, Identifiable, Sendable {
    var agentID: String
    var title: String
    var createdAt: Date

    var id: String { agentID }

    init(agentID: String, title: String = "", createdAt: Date = Date()) {
        self.agentID = agentID
        self.title = title
        self.createdAt = createdAt
    }
}

/// 按 `server.id + rootSessionID` 持久化旁路会话 handle 列表。
/// 列表存于 `UserDefaults`（key `feral.kimi.btw.<serverID>.<rootSessionID>`），JSON Codable 数组。
nonisolated final class KimiBtwSessionStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(serverID: String, sessionID: String) -> String {
        "feral.kimi.btw.\(serverID).\(sessionID)"
    }

    /// 首问预览标题：去首尾空白与换行，最多 20 个字符。
    static func previewTitle(from text: String?) -> String {
        guard let text else { return "" }
        let collapsed = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isNewline })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "" }
        return String(collapsed.prefix(20))
    }

    func all(serverID: String, sessionID: String) -> [KimiBtwHandle] {
        lock.lock()
        defer { lock.unlock() }
        return load(serverID: serverID, sessionID: sessionID)
    }

    @discardableResult
    func add(
        _ handle: KimiBtwHandle, serverID: String, sessionID: String
    ) -> KimiBtwHandle {
        lock.lock()
        defer { lock.unlock() }
        var handles = load(serverID: serverID, sessionID: sessionID)
        if let index = handles.firstIndex(where: { $0.agentID == handle.agentID }) {
            handles[index] = handle
        } else {
            handles.append(handle)
        }
        save(handles, serverID: serverID, sessionID: sessionID)
        return handle
    }

    func updateTitle(
        agentID: String, title: String, serverID: String, sessionID: String
    ) {
        lock.lock()
        defer { lock.unlock() }
        var handles = load(serverID: serverID, sessionID: sessionID)
        guard let index = handles.firstIndex(where: { $0.agentID == agentID }),
              handles[index].title != title
        else { return }
        handles[index].title = title
        save(handles, serverID: serverID, sessionID: sessionID)
    }

    func remove(agentID: String, serverID: String, sessionID: String) {
        lock.lock()
        defer { lock.unlock() }
        var handles = load(serverID: serverID, sessionID: sessionID)
        let before = handles.count
        handles.removeAll { $0.agentID == agentID }
        guard handles.count != before else { return }
        save(handles, serverID: serverID, sessionID: sessionID)
    }

    func clear(serverID: String, sessionID: String) {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: Self.key(serverID: serverID, sessionID: sessionID))
    }

    private func load(serverID: String, sessionID: String) -> [KimiBtwHandle] {
        guard let data = defaults.data(
            forKey: Self.key(serverID: serverID, sessionID: sessionID)
        ) else { return [] }
        return (try? JSONDecoder().decode([KimiBtwHandle].self, from: data)) ?? []
    }

    private func save(
        _ handles: [KimiBtwHandle], serverID: String, sessionID: String
    ) {
        let key = Self.key(serverID: serverID, sessionID: sessionID)
        if handles.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(handles) else { return }
        defaults.set(data, forKey: key)
    }
}
