import AlertToast
import Combine
import SwiftUI
import UIKit

/// Chat 根页：本地会话列表，底部是本轮新会话的输入框。顶栏由 HomeView 统一绘制。
struct ConversationListView: View {
    let store: ChatStore?
    let selectedModel: ChatModel
    @Binding var speechEnabled: Bool
    let showsComposer: Bool
    let onOpenConversation: (UUID) -> Void
    let onStartConversation: () -> Void
    let onRename: (ConversationSummary) -> Void
    let onDelete: (UUID) -> Void
    let onOpenSettings: () -> Void

    @State private var keyboardVisible = false
    @State private var isShowingToast = false
    @State private var toastText = ""

    var body: some View {
        List {
            if conversations.isEmpty {
                Text("还没有会话。在下面问一句就有了。")
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            ForEach(ConversationLog.sections(from: conversations)) { group in
                Section {
                    ForEach(group.conversations) { conversation in
                        row(conversation)
                    }
                } header: {
                    Text(group.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: ChatTopBarMetrics.height)
        }
        .scrollContentBackground(.hidden)
        .background(FeralTheme.chatBackground)
        .contentMargins(.horizontal, 4, for: .scrollContent)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsComposer {
                ChatComposerHost(
                    store: store,
                    modelTitle: selectedModel.title,
                    keyboardVisible: keyboardVisible,
                    willStartConversation: onStartConversation,
                    onOpenSettings: onOpenSettings,
                    onError: showToast
                )
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillShowNotification
        )) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillHideNotification
        )) { _ in
            keyboardVisible = false
        }
        .toast(isPresenting: $isShowingToast, duration: 2) {
            AlertToast(displayMode: .alert, type: .regular, title: toastText)
        }
    }

    private func showToast(_ message: String) {
        toastText = message
        isShowingToast = true
    }

    private var conversations: [ConversationSummary] {
        store?.conversations ?? []
    }

    private func row(_ conversation: ConversationSummary) -> some View {
        Button {
            onOpenConversation(conversation.id)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(conversation.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !conversation.preview.isEmpty {
                        Text(conversation.preview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 4) {
                    Text(conversation.timeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if conversation.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if isWorking(conversation) {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("conversationList.row.\(conversation.id)")
        .listRowInsets(EdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .contextMenu {
            Button {
                store?.togglePinned(conversation.id)
            } label: {
                Label(
                    conversation.isPinned ? "取消置顶" : "置顶",
                    systemImage: conversation.isPinned ? "pin.slash" : "pin"
                )
            }
            Button {
                onRename(conversation)
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            Button(role: .destructive) {
                onDelete(conversation.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func isWorking(_ conversation: ConversationSummary) -> Bool {
        guard let store else { return false }
        return store.isSending && conversation.id == store.conversationID
    }
}
