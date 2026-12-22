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
    let id: String
    let sessionID: String?
    let title: String
    let detail: String?
    let agent: String?
    let phase: RemoteSubagentPhase
    var activity: String? = nil
}

nonisolated struct RemoteSubagentBarSummary: Equatable, Sendable {
    var active: Int
    var waiting: Int
}

/// 把根/子会话消息里的子代理工具调用映射为卡片和数量条。
nonisolated enum RemoteSubagentPresenter {
    static func card(
        for tool: RemoteTool,
        subagentSessions: [String: RemoteSession],
        activeSessionIDs: Set<String>,
        pendingPermissions: [RemotePermissionRequest],
        pendingForms: [RemoteFormRequest],
        supportsSubagents: Bool,
        subagentActivity: [String: String] = [:]
    ) -> RemoteSubagentCardModel? {
        guard supportsSubagents, tool.isSubagentCall else { return nil }
        let child = tool.subagentSessionID.flatMap { subagentSessions[$0] }
        let agent = nonEmpty(tool.subagentAgent) ?? nonEmpty(child?.agent)
        let childTitle = nonEmpty(child?.title)
        let agentTitle = RemoteTurnLabel.capitalized(agent)
        let title = childTitle ?? agentTitle ?? "子代理"
        let description = nonEmpty(tool.subagentDescription)
        let detail = description ?? (
            agentTitle != nil && agentTitle != title ? agentTitle : nil
        )
        let phase = phase(
            of: tool, childID: tool.subagentSessionID,
            activeSessionIDs: activeSessionIDs,
            pendingPermissions: pendingPermissions, pendingForms: pendingForms
        )
        return RemoteSubagentCardModel(
            id: tool.id,
            sessionID: tool.subagentSessionID,
            title: title,
            detail: detail,
            agent: agent,
            phase: phase,
            activity: phase == .running
                ? tool.subagentSessionID.flatMap { subagentActivity[$0] } : nil
        )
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
        guard supportsSubagents else { return [] }
        return tools.compactMap {
            card(
                for: $0, subagentSessions: subagentSessions,
                activeSessionIDs: activeSessionIDs,
                pendingPermissions: pendingPermissions,
                pendingForms: pendingForms, supportsSubagents: true,
                subagentActivity: subagentActivity
            )
        }
    }

    static func barSummary(
        rootSessionID: String?,
        parentIDs: [String: String?],
        tools: [RemoteTool],
        subagentSessions: [String: RemoteSession],
        activeSessionIDs: Set<String>,
        pendingPermissions: [RemotePermissionRequest],
        pendingForms: [RemoteFormRequest],
        supportsSubagents: Bool
    ) -> RemoteSubagentBarSummary {
        guard supportsSubagents, let rootSessionID else {
            return RemoteSubagentBarSummary(active: 0, waiting: 0)
        }
        let candidates = descendants(of: rootSessionID, parentIDs: parentIDs, sessions: subagentSessions)
        let waitingIDs = Set(
            candidates.filter { id in
                pendingPermissions.contains { $0.sessionID == id }
                    || pendingForms.contains { $0.sessionID == id && !$0.isGlobal }
            }
        )
        let activeIDs = Set(
            candidates.filter { activeSessionIDs.contains($0) && !waitingIDs.contains($0) }
        )
        let startingTools = Set(
            tools.compactMap { tool -> String? in
                guard tool.isSubagentCall, tool.status == .running,
                      nonEmpty(tool.subagentSessionID) == nil
                else { return nil }
                return tool.id
            }
        )
        return RemoteSubagentBarSummary(
            active: activeIDs.count + startingTools.count,
            waiting: waitingIDs.count
        )
    }

    private static func phase(
        of tool: RemoteTool,
        childID: String?,
        activeSessionIDs: Set<String>,
        pendingPermissions: [RemotePermissionRequest],
        pendingForms: [RemoteFormRequest]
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

    private static func descendants(
        of rootID: String,
        parentIDs: [String: String?],
        sessions: [String: RemoteSession]
    ) -> Set<String> {
        var links: [String: String] = [:]
        for (child, parent) in parentIDs {
            if let parent = nonEmpty(parent) {
                links[child] = parent
            }
        }
        // 元数据里带了 parentID 但 lineage 表暂缺时补齐；已有 lineage 不被覆盖。
        for (id, session) in sessions where links[id] == nil {
            if let parent = nonEmpty(session.parentID) {
                links[id] = parent
            }
        }
        var result: Set<String> = [rootID]
        var changed = true
        while changed {
            changed = false
            for (child, parent) in links where result.contains(parent) {
                if result.insert(child).inserted { changed = true }
            }
        }
        result.remove(rootID)
        return result
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "未命名会话" else { return nil }
        return trimmed
    }
}
