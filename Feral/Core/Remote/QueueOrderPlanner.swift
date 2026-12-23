import Foundation

nonisolated enum QueueMoveDirection: String, Equatable, Sendable {
    case up
    case down
    case top
    case bottom
}

/// 一次队列重排的纯计划：`beforePromptID == nil` 表示移到队尾（请求省略 `before_prompt_id`）。
nonisolated struct QueueMovePlan: Equatable, Sendable {
    var itemID: String
    var beforePromptID: String?
    var orderedIDs: [String]
}

/// 实时队列排序纯逻辑：把「上移/下移/移到队首/队尾」换算成 KAP `:move` 的 `before_prompt_id`。
nonisolated enum QueueOrderPlanner {
    static func plan(
        itemIDs: [String], moving itemID: String, direction: QueueMoveDirection
    ) -> QueueMovePlan? {
        guard let index = itemIDs.firstIndex(of: itemID) else { return nil }
        switch direction {
        case .up:
            guard index > 0 else { return nil }
            var ids = itemIDs
            let before = itemIDs[index - 1]
            ids.swapAt(index, index - 1)
            return QueueMovePlan(itemID: itemID, beforePromptID: before, orderedIDs: ids)
        case .down:
            guard index < itemIDs.count - 1 else { return nil }
            var ids = itemIDs
            ids.swapAt(index, index + 1)
            let before: String? = index + 2 < itemIDs.count ? itemIDs[index + 2] : nil
            return QueueMovePlan(itemID: itemID, beforePromptID: before, orderedIDs: ids)
        case .top:
            guard index > 0 else { return nil }
            var ids = itemIDs
            ids.remove(at: index)
            ids.insert(itemID, at: 0)
            return QueueMovePlan(itemID: itemID, beforePromptID: itemIDs[0], orderedIDs: ids)
        case .bottom:
            guard index < itemIDs.count - 1 else { return nil }
            var ids = itemIDs
            ids.remove(at: index)
            ids.append(itemID)
            return QueueMovePlan(itemID: itemID, beforePromptID: nil, orderedIDs: ids)
        }
    }

    static func reordered(items: [RemoteInboxItem], ids: [String]) -> [RemoteInboxItem] {
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        var seen = Set<String>()
        var result: [RemoteInboxItem] = []
        for id in ids {
            guard let item = byID[id], seen.insert(id).inserted else { continue }
            result.append(item)
        }
        for item in items where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }
}
