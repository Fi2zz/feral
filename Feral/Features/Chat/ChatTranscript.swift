import SwiftData
import SwiftUI

/// 对话流：当前会话的消息 + 正在流式说的那句 + 思考中提示。
///
/// 只画当前这一段——要翻别的会话走历史列表，不在同一屏上叠着显示。
struct ChatTranscript: View {
    let messages: [KimiChatMessage]
    let streamingText: String
    let streamingReasoning: String
    let isSending: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if messages.isEmpty && !isSending {
                        emptyHint
                    }
                    ForEach(messages) { message in
                        messageRow(message)
                    }
                    if isSending {
                        streamingBubble
                    }
                    // 滚动锚点：流式追加时把它滚进视野。
                    Color.clear.frame(height: 1).id(anchor)
                }
                .padding()
            }
            .onChange(of: messages.count) { _, _ in scrollToEnd(proxy) }
            .onChange(of: streamingText) { _, _ in scrollToEnd(proxy) }
            .onChange(of: streamingReasoning) { _, _ in scrollToEnd(proxy) }
            .onChange(of: isSending) { _, _ in scrollToEnd(proxy) }
        }
    }

    /// 一条消息占的行：气泡本身 + 联网搜索这类系统侧记录。搜索是 App 做的事，
    /// 放左侧、不进用户气泡。
    @ViewBuilder
    private func messageRow(_ message: KimiChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Bubble(message: message)
            if message.role == .user, !message.searchHits.isEmpty {
                SearchNote(hits: message.searchHits)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var anchor: String { "chat-bottom" }

    private var emptyHint: some View {
        Text("问点什么吧，比如「帮我写一段周报开头」。")
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var streamingBubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !streamingReasoning.isEmpty {
                CollapsibleNote(
                    title: "思考中…",
                    systemImage: "brain.head.profile",
                    initiallyExpanded: true
                ) {
                    Text(streamingReasoning)
                }
            }
            if streamingText.isEmpty {
                TypingIndicator()
            } else {
                MarkdownText(text: streamingText)
                    .padding(10)
                    .background(bubbleBackground(for: .assistant), in: .rect(cornerRadius: 12))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.15)) {
            proxy.scrollTo(anchor, anchor: .bottom)
        }
    }
}

/// 一个气泡。助手消息走 markdown，用户消息是纯文本；附件显示在气泡上方。
struct Bubble: View {
    let message: KimiChatMessage

    var body: some View {
        HStack(alignment: .bottom) {
            if message.role == .user { Spacer(minLength: 40) }
            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 6) {
                if message.role == .assistant, !message.reasoning.isEmpty {
                    CollapsibleNote(title: "思考过程", systemImage: "brain.head.profile") {
                        Text(message.reasoning)
                    }
                }
                if !message.attachments.isEmpty {
                    attachmentsView
                }
                content
            }
            if message.role == .assistant { Spacer(minLength: 40) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !message.content.isEmpty {
            if message.role == .assistant {
                MarkdownText(text: message.content)
                    .padding(10)
                    .background(bubbleBackground(for: .assistant), in: .rect(cornerRadius: 12))
            } else {
                Text(message.content)
                    .padding(10)
                    .background(bubbleBackground(for: .user), in: .rect(cornerRadius: 12))
            }
        }
    }

    private var attachmentsView: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 6) {
            ForEach(message.attachments.sorted { $0.createdAt < $1.createdAt }, id: \.id) { attachment in
                if attachment.kind == .image, let image = attachment.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 180, maxHeight: 180)
                        .clipShape(.rect(cornerRadius: 12))
                } else {
                    Label(attachment.fileName, systemImage: "doc.text")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.secondary.opacity(0.1), in: .capsule)
                }
            }
        }
    }
}

/// 联网搜索的系统侧记录。左对齐、跟助手同侧，用中性色，不抢对话内容。
private struct SearchNote: View {
    let hits: [SearchHit]

    var body: some View {
        CollapsibleNote(title: "搜索了 \(hits.count) 条结果", systemImage: "globe") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(hits) { hit in
                    row(hit)
                }
            }
        }
    }

    private func row(_ hit: SearchHit) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !hit.title.isEmpty {
                Text(hit.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
            }
            if !hit.url.isEmpty, let url = URL(string: hit.url) {
                Link(hit.url, destination: url)
                    .font(.caption2)
                    .lineLimit(1)
            }
            if !hit.snippet.isEmpty {
                Text(hit.snippet)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
    }
}

/// 气泡底色。用户淡强调色，助手淡灰。
func bubbleBackground(for role: ChatRole) -> Color {
    role == .user ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.12)
}

/// 「正在生成」提示。正文还没来时占位；思考内容另走 `CollapsibleNote`。
private struct TypingIndicator: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("正在生成…")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// 默认收起的一段补充内容：点标题展开。思考和搜索快照都走它，长内容不占屏。
struct CollapsibleNote<Content: View>: View {
    let title: String
    let systemImage: String
    var tint: Color = .secondary
    let content: Content

    @State private var isExpanded: Bool

    init(
        title: String,
        systemImage: String,
        tint: Color = .secondary,
        initiallyExpanded: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.content = content()
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.18)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: systemImage)
                    Text(title).lineLimit(1)
                    if isExpanded {
                        Image(systemName: "chevron.up")
                    } else {
                        Image(systemName: "chevron.down")
                    }
                }
                .font(.caption)
                .foregroundStyle(tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(tint.opacity(0.1), in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "收起" : "展开")

            if isExpanded {
                content
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(tint.opacity(0.06), in: .rect(cornerRadius: 10))
            }
        }
    }
}
