import Foundation

/// 项目选择弹窗的排序：置顶项目保持原有相对顺序排前，其余保持服务器顺序。
nonisolated enum RemoteProjectOrdering {
    static func ordered(
        projects: [RemoteProject],
        pinned: Set<String>
    ) -> [RemoteProject] {
        projects.enumerated()
            .sorted { lhs, rhs in
                let leftPinned = pinned.contains(lhs.element.id)
                let rightPinned = pinned.contains(rhs.element.id)
                if leftPinned != rightPinned { return leftPinned }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}
