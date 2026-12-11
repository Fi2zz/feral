import Foundation

/// 电脑页按项目归类的会话组。
nonisolated struct RemoteSessionProjectGroup: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let directory: String
    let sessions: [RemoteSession]
}

nonisolated enum RemoteSessionGrouping {
    /// 组顺序按项目第一次出现的位置；置顶项目保持原有相对顺序排在最前。
    static func groups(
        sessions: [RemoteSession],
        projects: [RemoteProject],
        pinnedProjects: Set<String> = []
    ) -> [RemoteSessionProjectGroup] {
        var order: [String] = []
        var buckets: [String: [RemoteSession]] = [:]

        for session in sessions {
            let key = session.projectID.isEmpty ? session.directory : session.projectID
            if buckets[key] == nil {
                order.append(key)
            }
            buckets[key, default: []].append(session)
        }

        let groups = order.map { key in
            let project = projects.first { $0.id == key }
            let sessions = buckets[key] ?? []
            return RemoteSessionProjectGroup(
                id: key,
                name: project?.displayName ?? fallbackName(for: sessions),
                directory: project?.directory ?? sessions.first?.directory ?? "",
                sessions: sessions
            )
        }

        return groups.enumerated()
            .sorted { lhs, rhs in
                let leftPinned = pinnedProjects.contains(lhs.element.id)
                let rightPinned = pinnedProjects.contains(rhs.element.id)
                if leftPinned != rightPinned { return leftPinned }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private static func fallbackName(for sessions: [RemoteSession]) -> String {
        guard let session = sessions.first else { return "会话" }
        let name = (session.directory as NSString).lastPathComponent
        return name.isEmpty ? session.directory : name
    }
}
