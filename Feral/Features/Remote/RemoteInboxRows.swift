import SwiftUI

/// 插话/排队中的消息。
struct RemoteInboxRows: View {
    let items: [RemoteInboxItem]
    let onCancel: (String) -> Void

    var body: some View {
        VStack(spacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.delivery == .steer
                          ? "arrow.turn.up.right" : "text.badge.plus")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(item.delivery == .steer ? "插话中" : "排队中")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(item.text)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button {
                        onCancel(item.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("取消这条消息")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.orange.opacity(0.08), in: .rect(cornerRadius: 12))
            }
        }
    }
}

/// 断网时留在本地的待发送消息。
struct RemoteOutboxRows: View {
    let items: [RemoteOutboxItem]
    let onRetry: (String) -> Void
    let onCancel: (String) -> Void
    var onEdit: (String) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 8) {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(statusText(item))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary(item))
                            .font(.caption)
                            .lineLimit(1)
                        if let error = item.lastError {
                            Text(error).font(.caption2).lineLimit(2)
                        }
                    }
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(actionTitle(item)) {
                        if needsEdit(item) { onEdit(item.id) }
                        else { onRetry(item.id) }
                    }
                    .font(.caption2)
                    Button {
                        onCancel(item.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("取消待发送消息")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.orange.opacity(0.08), in: .rect(cornerRadius: 12))
            }
        }
    }

    private func statusText(_ item: RemoteOutboxItem) -> String {
        switch item.state {
        case .pending: "待发送"
        case .uncertain: "送达未确认"
        case .conflict: "内容冲突"
        case .attachmentExpired: "附件不可用"
        }
    }

    private func actionTitle(_ item: RemoteOutboxItem) -> String {
        needsEdit(item) ? "编辑后重发" : "重试"
    }

    private func needsEdit(_ item: RemoteOutboxItem) -> Bool {
        if item.state == .conflict || item.state == .attachmentExpired { return true }
        return item.submissionMode == .post && item.contentData == nil
    }

    private func summary(_ item: RemoteOutboxItem) -> String {
        if !item.text.isEmpty { return item.text }
        let count = item.images.count + item.files.count
        return count > 0 ? "\(count) 个附件" : (item.lastError ?? "空消息")
    }
}
