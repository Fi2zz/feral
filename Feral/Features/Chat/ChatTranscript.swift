import MarkdownUI
import SwiftData
import SwiftUI
import UIKit

/// 对话流：当前会话的消息 + 正在流式说的那句 + 思考与搜索记录。
///
/// 助手消息全宽铺开，用户消息右侧气泡。滚动、贴底与键盘避让由外层
/// `ChatScrollSurface` 负责，这里只渲染内容。
struct ChatTranscript: View {
    let conversationID: UUID
    let messages: [KimiChatMessage]
    let streamingText: String
    let streamingReasoning: String
    let isSending: Bool
    let isSearching: Bool
    let isAgentWorking: Bool
    let agentActivities: [AgentActivityItem]
    let subagentLive: SubAgentLiveStore?
    let speaker: TtsSpeaker
    let onDismissFailure: (UUID) -> Void
    let onStopSubagent: (Int) -> Void
    /// 用户气泡的最大宽度；由滚动容器把宽度传进来。
    let bubbleMaxWidth: CGFloat
    /// 非流式回答等待期间显示的话；为空时用默认的转圈。
    var loadingCaption: String? = nil
    /// 当前钉在滚动容器顶部的消息；用于量出它能否滚到顶部。
    var pinnedID: AnyHashable? = nil
    /// 当前会话的前情摘要（有则显示在消息流顶部的折叠卡）。
    var contextSummary: ChatContextSummary? = nil

    @State private var cache = MarkdownContentCache()
    @State private var subagentSelection: SubAgentSelection?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if let contextSummary,
               !contextSummary.summaryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContextSummaryCard(
                    summary: contextSummary,
                    coveredMessages: messages.filter {
                        $0.role != .failure && $0.createdAt <= contextSummary.summarizedThroughDate
                    }
                )
            }
            ForEach(messages) { message in
                messageRow(message)
            }
            if showsStreamingRow {
                streamingRow
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .onChange(of: conversationID) { _, _ in
            cache.retain(ids: Set(messages.map(\.id)))
        }
        .sheet(item: $subagentSelection) { selection in
            SubAgentDetailSheet(
                selection: selection,
                live: subagentLive,
                onStop: onStopSubagent
            )
        }
    }

    // MARK: - 消息

    @ViewBuilder
    private func messageRow(_ message: KimiChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if message.role == .failure {
                ChatFailureBanner(failure: message.content) {
                    onDismissFailure(message.id)
                }
            } else if message.role == .assistant {
                let displayText = ContextCompactor.displayContent(for: message)
                VStack(alignment: .leading, spacing: 10) {
                    if !message.reasoning.isEmpty {
                        ReasoningNote(
                            text: message.reasoning,
                            seconds: message.reasoningSeconds,
                            isStreaming: false
                        )
                    }
                    if !message.subagentRuns.isEmpty {
                        let summaries = message.subagentRuns.enumerated().map {
                            SubAgentSummary.persisted($0.element, index: $0.offset)
                        }
                        AgentRecruitCard(summaries: summaries) { summary, group in
                            subagentSelection = SubAgentSelection(selected: summary, group: group)
                        }
                    }
                    if !message.attachments.isEmpty {
                        attachmentsView(message)
                    }
                    assistantMarkdown(message, text: displayText)
                        .markdownTheme(FeralMarkdownTheme.theme)
                    HStack(spacing: 8) {
                        if ContextCompactor.isStopped(message) {
                            Text("已停止")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.12), in: .capsule)
                                .accessibilityIdentifier("message.stoppedBadge.\(message.id)")
                        }
                        MessageSpeechButton(
                            speaker: speaker,
                            item: TtsSpeechItem(id: message.id.uuidString, text: displayText)
                        )
                        MessageCopyButton(
                            text: displayText,
                            accessibilityID: "message.copy.\(message.id)"
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .trailing, spacing: 6) {
                    if let badge = message.skillBadge?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !badge.isEmpty {
                        Label(badge, systemImage: "sparkles")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.12), in: .capsule)
                            .accessibilityIdentifier("message.skillBadge.\(message.id)")
                    }
                    if !message.attachments.isEmpty {
                        attachmentsView(message)
                    }
                    if !message.content.isEmpty {
                        Text(message.content)
                            .font(.body)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                Color.accentColor.opacity(0.14),
                                in: .rect(cornerRadius: 20)
                            )
                            .frame(maxWidth: bubbleMaxWidth, alignment: .trailing)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if message.role == .user, !message.searchHits.isEmpty {
                SearchNote(hits: message.searchHits)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // ScrollViewReader 的锚点：发送后把这条用户消息钉在顶部。
        .id(message.id)
        .reportingPinnedRow(
            id: AnyHashable(message.id),
            isPinned: pinnedID == AnyHashable(message.id)
        )
    }

    /// 老记录 `content` 里拼过「（已停止）」后缀时绕开正文缓存渲染剥掉后缀的文本，其余走解析缓存。
    private func assistantMarkdown(_ message: KimiChatMessage, text: String) -> Markdown {
        if text == message.content {
            return Markdown(cache.content(for: message))
        }
        return Markdown(MarkdownContent(MarkdownImagePreprocessor.process(text)))
    }

    @ViewBuilder
    private func attachmentsView(_ message: KimiChatMessage) -> some View {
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

    private var streamingRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !streamingReasoning.isEmpty {
                ReasoningNote(
                    text: streamingReasoning,
                    seconds: 0,
                    isStreaming: true
                )
            }
            if isAgentWorking {
                if agentActivities.isEmpty {
                    if streamingText.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("主代理正在工作，完成后显示回答")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    AgentRecruitCard(summaries: agentActivities.map(SubAgentSummary.live)) { summary, group in
                        subagentSelection = SubAgentSelection(selected: summary, group: group)
                    }
                }
                // 子代理卡片保留在上方；主回答最终段一旦开始流式就逐字渲染，不再等全部跑完一次性砸全文。
                if !streamingText.isEmpty {
                    Markdown(streamingMarkdown)
                        .markdownTheme(FeralMarkdownTheme.streamingTheme)
                }
            } else if TranscriptPresentation.showsLoadingIndicator(
                isSending: isSending,
                isSearching: isSearching,
                hasStreamingText: !streamingText.isEmpty,
                hasStreamingReasoning: !streamingReasoning.isEmpty,
                hasSearchResults: messages.last(where: { $0.role == .user })?.searchHits.isEmpty == false
            ) {
                if let loadingCaption {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(loadingCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(loadingCaption)
                } else {
                    TypingIndicator()
                }
            } else if !streamingText.isEmpty {
                Markdown(streamingMarkdown)
                    .markdownTheme(FeralMarkdownTheme.streamingTheme)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 搜索阶段还没有任何内容时不留空行；一旦有正文、思考或 spinner 就显示。
    private var showsStreamingRow: Bool {
        guard isSending else { return false }
        return !streamingText.isEmpty || !streamingReasoning.isEmpty || !isSearching
    }

    private var streamingMarkdown: MarkdownContent {
        let text = streamingText.contains("![")
            ? MarkdownImagePreprocessor.process(streamingText)
            : streamingText
        return MarkdownContent(text)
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

/// 思考过程：一行「已思考（用时 N 秒）」，点开是浅灰面板。
private struct ReasoningNote: View {
    let text: String
    let seconds: Int
    let isStreaming: Bool

    @State private var isExpanded: Bool

    init(text: String, seconds: Int, isStreaming: Bool) {
        self.text = text
        self.seconds = seconds
        self.isStreaming = isStreaming
        _isExpanded = State(initialValue: isStreaming)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.18)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "收起" : "展开")

            if isExpanded {
                ReasoningText(text: text)
            }
        }
    }

    private var title: String {
        if isStreaming { return "思考中…" }
        guard seconds > 0 else { return "已思考" }
        return "已思考（用时 \(seconds) 秒）"
    }
}

/// 正文还没来时的占位：只转圈，不写「正在生成」。
/// 思考内容另走 `CollapsibleNote`。
private struct TypingIndicator: View {
    var body: some View {
        ProgressView()
            .controlSize(.small)
            .accessibilityLabel("正在生成")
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
