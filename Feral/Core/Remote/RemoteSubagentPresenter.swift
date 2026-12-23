import Foundation

/// 子代理卡片的状态；与 UI 无关，纯值映射。
nonisolated enum RemoteSubagentPhase: Equatable, Sendable {
    case starting
    case running
    case waiting
    case done
    case failed
}

nonisolated struct RemoteSubagentCardModel: Identifiable, Equatable, Sendable {
    var id: String
    var sessionID: String?
    var title: String
    var detail: String?
    var agent: String?
    var phase: RemoteSubagentPhase
    var activity: String? = nil
}

nonisolated struct RemoteSubagentBarSummary: Equatable, Sendable {
    var active: Int
    var waiting: Int
}

/// 把根/子会话消息里的子代理工具调用映射为卡片。
nonisolated enum RemoteSubagentPresenter {
    private struct Scope {
        var sessions: [String: RemoteSession]
        var active: Set<String>
        var permissions: [RemotePermissionRequest]
        var forms: [RemoteFormRequest]
        var activity: [String: String]
        var enabled: Bool
    }

    static func card(
        for tool: RemoteTool,
        subagentSessions: [String: RemoteSession],
        activeSessionIDs: Set<String>,
        pendingPermissions: [RemotePermissionRequest],
        pendingForms: [RemoteFormRequest],
        supportsSubagents: Bool,
        subagentActivity: [String: String] = [:],
        childSessionID: String? = nil
    ) -> RemoteSubagentCardModel? {
        let scope = Scope(
            sessions: subagentSessions, active: activeSessionIDs,
            permissions: pendingPermissions, forms: pendingForms,
            activity: subagentActivity, enabled: supportsSubagents
        )
        return makeCard(tool: tool, childID: childSessionID ?? tool.subagentSessionID, scope: scope)
    }

    static func cards(
        tools: [RemoteTool],
        subagentSessions: [String: RemoteSession],
        activeSessionIDs: Set<String>,
        pendingPermissions: [RemotePermissionRequest],
        pendingForms: [RemoteFormRequest],
        supportsSubagents: Bool,
        subagentActivity: [String: String] = [:]
    ) -> [RemoteSubagentCardModel] {
        let scope = Scope(
            sessions: subagentSessions, active: activeSessionIDs,
            permissions: pendingPermissions, forms: pendingForms,
            activity: subagentActivity, enabled: supportsSubagents
        )
        return tools.flatMap { cardsForTool($0, scope: scope) }
    }

    private static func cardsForTool(_ tool: RemoteTool, scope: Scope) -> [RemoteSubagentCardModel] {
        guard scope.enabled, tool.isSubagentCall else { return [] }
        let ids = childIDs(for: tool)
        guard ids.count > 1 else {
            return makeCard(tool: tool, childID: ids.first, scope: scope).map { [$0] } ?? []
        }
        return ids.enumerated().compactMap { index, childID in
            guard var card = makeCard(tool: tool, childID: childID, scope: scope) else { return nil }
            card.id = "\(tool.id)#\(childID)"
            card.title = nonEmpty(scope.sessions[childID]?.title) ?? "成员 \(index + 1)"
            let items = tool.subagentItemSummaries
            card.detail = (items.indices.contains(index) ? nonEmpty(items[index]) : nil)
                ?? nonEmpty(tool.subagentDescription) ?? card.detail
            return card
        }
    }

    private static func childIDs(for tool: RemoteTool) -> [String] {
        if !tool.subagentSessionIDs.isEmpty {
            var seen: Set<String> = []
            return tool.subagentSessionIDs.filter { seen.insert($0).inserted }
        }
        return nonEmpty(tool.subagentSessionID).map { [$0] } ?? []
    }

    private static func makeCard(tool: RemoteTool, childID: String?, scope: Scope) -> RemoteSubagentCardModel? {
        guard scope.enabled, tool.isSubagentCall else { return nil }
        let child = childID.flatMap { scope.sessions[$0] }
        let agent = nonEmpty(tool.subagentAgent) ?? nonEmpty(child?.agent)
        let childTitle = nonEmpty(child?.title)
        let agentTitle = RemoteTurnLabel.capitalized(agent)
        let title = childTitle ?? agentTitle ?? "子代理"
        let description = nonEmpty(tool.subagentDescription)
        let detail = description ?? (agentTitle != nil && agentTitle != title ? agentTitle : nil)
        let phase = phase(
            of: tool, childID: childID, activeSessionIDs: scope.active,
            pendingPermissions: scope.permissions, pendingForms: scope.forms
        )
        return RemoteSubagentCardModel(
            id: tool.id, sessionID: childID, title: title, detail: detail,
            agent: agent, phase: phase,
            activity: phase == .running ? childID.flatMap { scope.activity[$0] } : nil
        )
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "未命名会话" else { return nil }
        return trimmed
    }
}

extension RemoteSubagentPresenter {
    private static func phase(
        of tool: RemoteTool, childID: String?, activeSessionIDs: Set<String>,
        pendingPermissions: [RemotePermissionRequest], pendingForms: [RemoteFormRequest]
    ) -> RemoteSubagentPhase {
        if tool.status == .failed { return .failed }
        if let childID {
            let waiting = pendingPermissions.contains { $0.sessionID == childID }
                || pendingForms.contains { $0.sessionID == childID && !$0.isGlobal }
            if waiting { return .waiting }
            if activeSessionIDs.contains(childID) { return .running }
        }
        if tool.status == .succeeded { return .done }
        if tool.status == .running, nonEmpty(childID) == nil { return .starting }
        return .running
    }
}
