import FeralSharedCore
import SwiftUI

/// Chat 搜索的一条命中：会话标题、时间、命中片段。
struct ConversationSearchRow: View {
    let result: ConversationSearchResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(result.conversationTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(DateFormat.monthDayText(result.createdAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(result.snippet)
                .font(.body)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityIdentifier("conversationSearch.result.\(result.messageID.uuidString)")
    }
}
