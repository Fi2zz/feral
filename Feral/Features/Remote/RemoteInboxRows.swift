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

    var body: some View {
        VStack(spacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 8) {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("待发送")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(item.text)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("重试") { onRetry(item.id) }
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
}
