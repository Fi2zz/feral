import SlideMenu
import SwiftUI

/// 历史会话：按最近活动倒序，点一条接着聊。空会话（开了还没说话）不会出现在这里。
struct ConversationListDrawer: View {
    let conversations: [ConversationSummary]
    let currentID: UUID
    let onSelect: (UUID) -> Void
    let onDelete: (UUID) -> Void
    let onStartNew: () -> Void

    @Environment(\.slideMenuToggle) private var slideMenuToggle
    @State private var menuConversation: ConversationSummary?

    var body: some View {
        NavigationStack {
            List {
                if conversations.isEmpty {
                    Text("还没有会话。问一句就有了。")
                        .foregroundStyle(.secondary)
                }
                ForEach(ConversationLog.sections(from: conversations)) { section in
                    Section {
                        ForEach(section.conversations) { conversation in
                            row(conversation)
                        }
                    } header: {
                        Text(section.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                            .padding(.horizontal, 8)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(.clear)
            .listRowBackground(Color(uiColor: .systemBackground))
            .navigationTitle("历史会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: closeDrawer) {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("关闭历史会话")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        onStartNew()
                        closeDrawer()
                    } label: {
                        Label("新会话", systemImage: "square.and.pencil")
                    }
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
    }

    private func closeDrawer() {
        slideMenuToggle()
    }

    private func row(_ conversation: ConversationSummary) -> some View {
        Button {
            onSelect(conversation.id)
            closeDrawer()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                titleColumn(conversation)
                Spacer(minLength: 8)
                trailingInfo(conversation)
            }
            .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .listRowInsets(EdgeInsets(top: 4, leading: 24, bottom: 4, trailing: 24))
        .listRowSeparator(.hidden)
        .listRowBackground(rowBackground(for: conversation))
        .contextMenu {
            deleteButton(for: conversation)
        }
    }

    private func rowBackground(for conversation: ConversationSummary) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(conversation.id == currentID ? Color.accentColor.opacity(0.12) : .clear)
            .padding(.horizontal, 4)
    }

    private func titleColumn(_ conversation: ConversationSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(conversation.title)
                .font(.body)
                .foregroundStyle(conversation.id == currentID ? Color.accentColor : .primary)
                .lineLimit(1)
        }
    }

    private func trailingInfo(_ conversation: ConversationSummary) -> some View {
        HStack(spacing: 6) {
            if conversation.id == currentID {
                Button {
                    menuConversation = conversation
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("会话操作")
            }
        }
        .popover(item: $menuConversation) { conversation in
            deleteButton(for: conversation)
                .padding()
                .presentationCompactAdaptation(.popover)
        }
    }

    private func deleteButton(for conversation: ConversationSummary) -> some View {
        Button(role: .destructive) {
            onDelete(conversation.id)
            menuConversation = nil
        } label: {
            Label("删除", systemImage: "trash")
        }
    }
}
