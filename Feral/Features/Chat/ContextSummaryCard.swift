import FeralSharedCore
import SwiftUI

/// 会话顶部的「前情摘要」折叠卡：收起时显示更新时间与摘要前 N 字，展开看全文，
/// 并可展开查看被摘要覆盖的原始消息（原文仍在 SwiftData，不删）。
struct ContextSummaryCard: View {
    let summary: ChatContextSummary
    var coveredMessages: [KimiChatMessage] = []

    @State private var isExpanded = false
    @State private var showOriginals = false

    /// 摘要预览：去首尾空白后截到 `limit` 字，超出补省略号。
    static func previewText(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(max(0, limit))) + "…"
    }

    /// 当前摘要实际覆盖的消息列表（供摘要卡展开原文）。
    static func coveredMessages(in messages: [KimiChatMessage], summary: ChatContextSummary) -> [KimiChatMessage] {
        messages.filter { $0.role != .failure && ContextCompactor.isCovered($0, by: summary) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.18)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "text.quote")
                    Text("前情摘要").fontWeight(.medium)
                    Text(DateFormat.shortDateTimeText(summary.updatedAt))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "收起摘要" : "展开完整摘要")

            if isExpanded {
                expandedBody
            } else {
                Text(Self.previewText(summary.summaryText, limit: 80))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: .rect(cornerRadius: 12))
        .accessibilityIdentifier("chat.contextSummaryCard")
    }

    @ViewBuilder
    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(summary.summaryText)
                .font(.callout)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Text("更新于 \(DateFormat.shortDateTimeText(summary.updatedAt))")
                if summary.tokensBefore > 0 {
                    Text("约 \(summary.tokensBefore) → \(summary.tokensAfter) tokens")
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)

            Text("早期原文仍保留在本机，不会删除。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if !coveredMessages.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.18)) { showOriginals.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(showOriginals ? "收起压缩前原文" : "查看压缩前原文（\(coveredMessages.count) 条）")
                        Image(systemName: showOriginals ? "chevron.up" : "chevron.right")
                            .font(.caption2)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if showOriginals {
                    originalsList
                }
            }
        }
    }

    private var originalsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(coveredMessages) { message in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(message.role == .user ? "用户" : (message.role == .assistant ? "助手" : "系统"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tertiary)
                        Text(ContextCompactor.displayContent(for: message))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxHeight: 260)
        .padding(8)
        .background(Color.secondary.opacity(0.06), in: .rect(cornerRadius: 8))
    }
}
