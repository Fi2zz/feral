import SwiftUI

extension RemoteSubagentPhase {
    var title: String {
        switch self {
        case .starting: "启动中"
        case .running: "运行中"
        case .waiting: "等待你的输入"
        case .done: "已完成"
        case .failed: "失败"
        }
    }
}

/// 根/子会话消息流里的子代理卡片。有子会话 ID 时可点开只读 sheet。
struct RemoteSubagentCardView: View {
    let card: RemoteSubagentCardModel
    let onOpen: (RemoteSubagentCardModel) -> Void

    var body: some View {
        Button {
            onOpen(card)
        } label: {
            content
        }
        .buttonStyle(.plain)
        .disabled(card.sessionID == nil)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(card.title)，\(card.phase.title)")
        .accessibilityHint(card.sessionID == nil ? "" : "打开子代理会话")
    }

    private var content: some View {
        HStack(alignment: .center, spacing: 10) {
            statusIcon
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if let detail = card.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if card.phase == .running, let activity = card.activity, !activity.isEmpty {
                    Text(activity)
                        .font(.caption)
                        .foregroundStyle(.primary.opacity(0.75))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Text(card.phase.title)
                    .font(.caption)
                    .foregroundStyle(card.phase == .waiting ? .orange : .secondary)
                    .lineLimit(1)
                if card.sessionID != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 14))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch card.phase {
        case .starting, .running:
            ProgressView()
                .controlSize(.small)
        case .waiting:
            Image(systemName: "questionmark.circle.fill")
                .foregroundStyle(.orange)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }
}

/// 输入框上方的运行中子代理数量条；等待输入优先。
struct RemoteSubagentBarView: View {
    let summary: RemoteSubagentBarSummary

    @ViewBuilder
    var body: some View {
        if summary.waiting > 0 {
            bar(
                text: "\(summary.waiting) 个子代理等待你的输入",
                accessibility: "\(summary.waiting) 个子代理等待你的输入"
            ) {
                Image(systemName: "questionmark.circle.fill")
                    .foregroundStyle(.orange)
            }
        } else if summary.active > 0 {
            bar(
                text: "\(summary.active) 个子代理运行中",
                accessibility: "\(summary.active) 个子代理运行中"
            ) {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    private func bar<Icon: View>(
        text: String,
        accessibility: String,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: 8) {
            icon()
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibility)
    }
}
