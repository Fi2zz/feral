import Foundation

extension RemoteSubagentPresenter {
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
                      nonEmpty(tool.subagentSessionID) == nil,
                      tool.subagentSessionIDs.isEmpty
                else { return nil }
                return tool.id
            }
        )
        return RemoteSubagentBarSummary(
            active: activeIDs.count + startingTools.count,
            waiting: waitingIDs.count
        )
    }

    private static func descendants(
        of rootID: String,
        parentIDs: [String: String?],
        sessions: [String: RemoteSession]
    ) -> Set<String> {
        var links: [String: String] = [:]
        for (child, parent) in parentIDs {
            if let parent = nonEmpty(parent) { links[child] = parent }
        }
        for (id, session) in sessions where links[id] == nil {
            if let parent = nonEmpty(session.parentID) { links[id] = parent }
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
}
