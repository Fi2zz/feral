import FeralSharedUI
import SwiftUI

/// Chat 搜索页：搜索所有会话正文，选中后回到调用方打开会话。
struct ConversationSearchPanel: View {
    let store: ChatStore?
    let onOpenConversation: (ConversationSearchResult) -> Void

    var body: some View {
        SearchPanel(
            placeholder: "搜索对话内容…",
            fieldIdentifier: "conversationSearch.field",
            emptyHint: "输入关键词，搜索所有会话的正文",
            noResultsHint: "没有匹配的对话",
            search: { store?.searchMessages($0) ?? [] },
            onSelect: onOpenConversation
        ) { result in
            ConversationSearchRow(result: result)
        }
    }
}
