import FeralSharedCore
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
    @State private var toast = ChatToastModel()
    @State private var voiceDraftID = UUID()
    @State private var sharePayload: RemoteSharePayload?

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
                    allowsImages: selectedModel.acceptsImages,
                    willStartConversation: onStartConversation,
                    onOpenSettings: onOpenSettings,
                    onError: { toast.show($0) },
                    sessionKey: .localDraft(voiceDraftID)
                )
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .observesKeyboardVisibility($keyboardVisible)
        .chatToast(toast)
        .sheet(item: $sharePayload) { payload in
            if let url = payload.fileURL {
                RemoteShareSheet(items: [url])
            } else if let text = payload.text {
                RemoteShareSheet(items: [text])
            }
        }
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
            if store != nil {
                Button {
                    _Concurrency.Task { await store?.regenerateTitle(for: conversation.id) }
                } label: {
                    Label("重新生成标题", systemImage: "arrow.triangle.2.circlepath")
                }
                Button {
                    exportMarkdown(conversation)
                } label: {
                    Label("导出 Markdown", systemImage: "square.and.arrow.up")
                }
                Button {
                    copyMarkdown(conversation)
                } label: {
                    Label("复制为 Markdown", systemImage: "doc.on.doc")
                }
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

    private func exportMarkdown(_ conversation: ConversationSummary) {
        guard let store else { return }
        do {
            let markdown = store.markdownForConversation(conversation.id, includeReasoning: true)
            let url = try ChatMarkdownExporter.writeTemporaryMarkdownFile(
                title: conversation.title,
                markdown: markdown
            )
            sharePayload = RemoteSharePayload(fileURL: url)
        } catch {
            toast.show("导出 Markdown 失败，请重试")
        }
    }

    private func copyMarkdown(_ conversation: ConversationSummary) {
        guard let store else { return }
        UIPasteboard.general.string = store.markdownForConversation(conversation.id, includeReasoning: true)
        toast.show("已复制 Markdown")
    }
}
