import FeralSharedCore
import SwiftUI

/// 聊天数据清理页：按会话多选，删整段会话或只清附件。
struct ChatDataCleanupView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var model: ChatDataCleanupModel
    @State private var pendingAction: CleanupAction?

    private enum CleanupAction: Identifiable {
        case clearAttachments
        case deleteConversations

        var id: Self { self }

        var title: String {
            switch self {
            case .clearAttachments: "清除所选附件？"
            case .deleteConversations: "删除所选会话？"
            }
        }

        var message: String {
            switch self {
            case .clearAttachments: "只删除图片和文本文件，消息文字会保留。"
            case .deleteConversations: "会话及其中所有消息会被永久删除。"
            }
        }

        var button: String {
            switch self {
            case .clearAttachments: "清除"
            case .deleteConversations: "删除"
            }
        }
    }

    init(store: ChatStore) {
        _model = State(initialValue: ChatDataCleanupModel(store: store))
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.rows.isEmpty {
                    ContentUnavailableView(
                        "没有聊天数据",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("本地会话已经清空。")
                    )
                } else {
                    List(model.rows) { row in
                        rowButton(row)
                    }
                }
            }
            .navigationTitle("聊天数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !model.rows.isEmpty {
                        Button(model.isAllSelected ? "取消全选" : "全选") {
                            model.toggleSelectAll()
                        }
                        .accessibilityIdentifier("storage.cleanup.selectAll")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !model.selection.isEmpty {
                    actionBar
                }
            }
            .confirmationDialog(
                pendingAction?.title ?? "",
                isPresented: pendingActionPresented,
                titleVisibility: .visible,
                presenting: pendingAction
            ) { action in
                Button(action.button, role: .destructive) {
                    perform(action)
                    pendingAction = nil
                }
                Button("取消", role: .cancel) { pendingAction = nil }
            } message: { action in
                Text(action.message)
            }
            .onAppear { model.reload() }
        }
    }

    private func rowButton(_ row: ConversationStorage) -> some View {
        let selected = model.selection.contains(row.id)
        return Button {
            model.toggle(row.id)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(
                        "\(row.messageCount) 条 · 文字 \(StorageFormat.text(for: row.usage.textBytes))"
                            + " · 附件 \(StorageFormat.text(for: row.usage.attachmentBytes))"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            Button("清除附件") {
                pendingAction = .clearAttachments
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("storage.cleanup.clearAttachments")

            Button("删除会话", role: .destructive) {
                pendingAction = .deleteConversations
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("storage.cleanup.deleteConversations")
        }
        .buttonStyle(.bordered)
        .padding()
        .background(.bar)
    }

    private var pendingActionPresented: Binding<Bool> {
        Binding(
            get: { pendingAction != nil },
            set: { if !$0 { pendingAction = nil } }
        )
    }

    private func perform(_ action: CleanupAction) {
        switch action {
        case .clearAttachments: model.clearSelectedAttachments()
        case .deleteConversations: model.deleteSelected()
        }
    }
}
