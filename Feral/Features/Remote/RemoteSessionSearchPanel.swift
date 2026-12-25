import FeralSharedUI
import SwiftUI

/// 电脑会话搜索页：按关键词搜索电脑上的 session，行上带工作、未读等项目状态。
struct RemoteSessionSearchPanel: View {
    let store: RemoteMonitorStore
    let onOpenSession: (RemoteSession) -> Void

    var body: some View {
        SearchPanel(
            placeholder: "搜索电脑上的会话",
            fieldIdentifier: "remoteSessionSearch.field",
            emptyHint: "输入关键词，搜索电脑上的会话",
            noResultsHint: "没有匹配的会话",
            debounce: .milliseconds(300),
            search: { await store.searchSessions($0) },
            onSelect: onOpenSession
        ) { session in
            RemoteSessionRow(
                session: session,
                isWorking: store.activeSessionIDs.contains(session.id),
                hasAttention: store.attentionSessionIDs.contains(session.id),
                isPinned: store.isPinned(session.id),
                isMuted: store.isMuted(session.id),
                showsProjectName: true
            )
        }
    }
}
