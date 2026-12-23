import SwiftUI

/// 插话/排队中的消息。Kimi 版支持展开、插话、编辑、排序与撤回。
struct RemoteInboxRows: View {
    let items: [RemoteInboxItem]
    /// Kimi 会话显示排队计数与行内菜单（版本不支持 queue frames 时仅隐藏插话/排序）。
    let showsKimiChrome: Bool
    let supportsQueueActions: Bool
    let onSteer: (String) -> Void
    let onEdit: (String) -> Void
    let onMove: ((String, QueueMoveDirection) -> Void)?
    let onCancel: (String) -> Void

    @State private var expandedIDs: Set<String> = []

    init(
        items: [RemoteInboxItem],
        showsKimiChrome: Bool = false,
        supportsQueueActions: Bool = false,
        onSteer: @escaping (String) -> Void = { _ in },
        onEdit: @escaping (String) -> Void = { _ in },
        onMove: ((String, QueueMoveDirection) -> Void)? = nil,
        onCancel: @escaping (String) -> Void
    ) {
        self.items = items
        self.showsKimiChrome = showsKimiChrome
        self.supportsQueueActions = supportsQueueActions
        self.onSteer = onSteer
        self.onEdit = onEdit
        self.onMove = onMove
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsKimiChrome {
                Text("排队 \(items.count) 条")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                inboxRow(item, index: index)
            }
        }
    }

    @ViewBuilder
    private func inboxRow(_ item: RemoteInboxItem, index: Int) -> some View {
        let expanded = expandedIDs.contains(item.id)
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.isCompaction
                  ? "rectangle.compress.vertical"
                  : (item.delivery == .steer ? "arrow.turn.up.right" : "text.badge.plus"))
                .font(.caption)
                .foregroundStyle(item.isCompaction ? .purple : .orange)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(badgeText(item))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(item.isCompaction ? .purple : .orange)
                    if item.isCompaction { badge("压缩") }
                    if item.delivery == .steer && !item.isCompaction { badge("插话") }
                }
                Button {
                    toggleExpanded(item.id)
                } label: {
                    Text(item.text)
                        .font(.caption)
                        .lineLimit(expanded ? nil : 3)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "收起排队消息" : "展开排队消息")
            }
            Spacer(minLength: 8)
            if supportsQueueActions && index == 0 {
                Button {
                    onSteer(item.id)
                } label: {
                    Text("插话")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .foregroundStyle(.white)
                        .background(Color.orange, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("立即插话")
                .accessibilityIdentifier("remote.inbox.steerFirst")
            }
            if showsKimiChrome {
                Menu {
                    if supportsQueueActions {
                        Button {
                            onSteer(item.id)
                        } label: {
                            Label("立即插话", systemImage: "arrow.turn.up.right")
                        }
                    }
                    Button {
                        onEdit(item.id)
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    if supportsQueueActions {
                        Divider()
                        Button {
                            onMove?(item.id, .up)
                        } label: {
                            Label("上移", systemImage: "arrow.up")
                        }
                        .disabled(index == 0)
                        Button {
                            onMove?(item.id, .down)
                        } label: {
                            Label("下移", systemImage: "arrow.down")
                        }
                        .disabled(index == items.count - 1)
                        Button {
                            onMove?(item.id, .top)
                        } label: {
                            Label("移到队首", systemImage: "arrow.up.to.line")
                        }
                        .disabled(index == 0)
                        Button {
                            onMove?(item.id, .bottom)
                        } label: {
                            Label("移到队尾", systemImage: "arrow.down.to.line")
                        }
                        .disabled(index == items.count - 1)
                    }
                    Divider()
                    Button(role: .destructive) {
                        onCancel(item.id)
                    } label: {
                        Label("撤回", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("排队消息操作")
            } else {
                Button {
                    onCancel(item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消这条消息")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.orange.opacity(0.08), in: .rect(cornerRadius: 12))
    }

    private func badgeText(_ item: RemoteInboxItem) -> String {
        if item.isCompaction { return "压缩中" }
        return item.delivery == .steer ? "插话中" : "排队中"
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.secondary.opacity(0.12), in: Capsule())
    }

    private func toggleExpanded(_ id: String) {
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }
}

/// 断网时留在本地的待发送消息。
struct RemoteOutboxRows: View {
    let items: [RemoteOutboxItem]
    let onRetry: (String) -> Void
    let onCancel: (String) -> Void
    var onEdit: (String) -> Void = { _ in }
    var onTakeover: (String) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 8) {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(statusText(item))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(item.lastErrorCode == 40931 ? .red : .orange)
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
                    if item.lastErrorCode == 40931 {
                        Button("接管并重发") {
                            onTakeover(item.id)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("remote.outbox.takeover")
                    }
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
                .background(
                    (item.lastErrorCode == 40931 ? Color.red : Color.orange).opacity(0.08),
                    in: .rect(cornerRadius: 12)
                )
            }
        }
    }

    private func statusText(_ item: RemoteOutboxItem) -> String {
        if item.lastErrorCode == 40931 { return "会话被占用" }
        switch item.state {
        case .pending: return "待发送"
        case .uncertain: return "送达未确认"
        case .conflict: return "内容冲突"
        case .attachmentExpired: return "附件不可用"
        }
    }

    private func actionTitle(_ item: RemoteOutboxItem) -> String {
        needsEdit(item) ? "编辑后重发" : "重试"
    }

    private func needsEdit(_ item: RemoteOutboxItem) -> Bool {
        if item.lastErrorCode == 40931 { return false }
        if item.state == .conflict || item.state == .attachmentExpired { return true }
        return item.submissionMode == .post && item.contentData == nil
    }

    private func summary(_ item: RemoteOutboxItem) -> String {
        if !item.text.isEmpty { return item.text }
        let count = item.images.count + item.files.count
        return count > 0 ? "\(count) 个附件" : (item.lastError ?? "空消息")
    }
}
