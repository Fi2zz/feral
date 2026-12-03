import Combine
import MarkdownUI
import SwiftData
import SwiftUI
import UIKit

/// 对话流：当前会话的消息 + 正在流式说的那句 + 思考与搜索记录。
///
/// 助手消息全宽铺开，用户消息右侧气泡。滚动只在用户停在底部附近时跟随；
/// 上滑离开就脱离，不让流式内容把人拽回底部。
struct ChatTranscript: View {
    let conversationID: UUID
    let messages: [KimiChatMessage]
    let streamingText: String
    let streamingReasoning: String
    let isSending: Bool
    let isSearching: Bool

    @State private var follow = ScrollFollowController()
    @State private var cache = MarkdownContentCache()
    @State private var userIsScrolling = false
    @State private var keyboardVisible = false

    private let bottomAnchor = "chat-bottom"

    var body: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(messages) { message in
                            messageRow(message, maxBubbleWidth: outer.size.width * 0.8)
                        }
                        if showsStreamingRow {
                            streamingRow
                        }
                        Color.clear
                            .frame(height: 1)
                            .id(bottomAnchor)
                            .background(bottomDistance(viewportHeight: outer.size.height))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .coordinateSpace(name: "transcriptScroll")
                .scrollDismissesKeyboard(.interactively)
                .modifier(UserScrollPhaseObserver { scrolling in
                    userIsScrolling = scrolling
                })
                .onPreferenceChange(BottomDistanceKey.self) { distance in
                    follow.update(
                        distanceToBottom: distance,
                        trigger: userIsScrolling ? .userScroll : .layoutChange
                    )
                }
                .modifier(ScrollDistanceObserver { distance in
                    follow.update(
                        distanceToBottom: distance,
                        trigger: userIsScrolling ? .userScroll : .layoutChange
                    )
                })
                .onReceive(NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillShowNotification
                )) { _ in
                    keyboardVisible = true
                    guard follow.isFollowing else { return }
                    // 等键盘把安全区撑开、布局完成后再贴底。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        scrollToBottom(proxy, animated: false)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillHideNotification
                )) { _ in
                    keyboardVisible = false
                }
                .markdownImageProvider(TapToLoadImageProvider())
                .markdownInlineImageProvider(PlaceholderInlineImageProvider())
                .markdownSoftBreakMode(.lineBreak)
                .textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    guard let scheme = url.scheme?.lowercased(),
                          scheme == "http" || scheme == "https" else {
                        return .discarded
                    }
                    return .systemAction
                })
                .overlay {
                    if messages.isEmpty && !isSending {
                        Text("尽管问")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    jumpToBottomButton(proxy)
                }
                .overlay(alignment: .bottom) {
                    if disclaimerVisible {
                        ChatDisclaimerBar()
                    }
                }
                .onAppear {
                    settleToBottom(proxy)
                }
                .onChange(of: messages.count) { _, _ in
                    if messages.last?.role == .user {
                        follow.userDidSend()
                    }
                    scrollIfFollowing(proxy)
                }
                .onChange(of: streamingText) { _, _ in
                    scrollIfFollowing(proxy)
                }
                .onChange(of: streamingReasoning) { _, _ in
                    scrollIfFollowing(proxy)
                }
                .onChange(of: isSending) { _, _ in
                    scrollIfFollowing(proxy)
                }
                .onChange(of: conversationID) { _, _ in
                    follow.reset()
                    cache.retain(ids: Set(messages.map(\.id)))
                    settleToBottom(proxy)
                }
            }
        }
    }

    private var disclaimerVisible: Bool {
        contentPresent && !keyboardVisible
    }

    private var contentPresent: Bool {
        !messages.isEmpty || isSending
    }

    // MARK: - 消息

    @ViewBuilder
    private func messageRow(_ message: KimiChatMessage, maxBubbleWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if message.role == .assistant {
                VStack(alignment: .leading, spacing: 10) {
                    if !message.reasoning.isEmpty {
                        ReasoningNote(
                            text: message.reasoning,
                            seconds: message.reasoningSeconds,
                            isStreaming: false
                        )
                    }
                    if !message.attachments.isEmpty {
                        attachmentsView(message)
                    }
                    Markdown(cache.content(for: message))
                        .markdownTheme(FeralMarkdownTheme.theme)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .trailing, spacing: 6) {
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
                            .frame(maxWidth: maxBubbleWidth, alignment: .trailing)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if message.role == .user, !message.searchHits.isEmpty {
                SearchNote(hits: message.searchHits)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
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
            if TranscriptPresentation.showsLoadingIndicator(
                isSending: isSending,
                isSearching: isSearching,
                hasStreamingText: !streamingText.isEmpty,
                hasStreamingReasoning: !streamingReasoning.isEmpty,
                hasSearchResults: messages.last(where: { $0.role == .user })?.searchHits.isEmpty == false
            ) {
                TypingIndicator()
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

    // MARK: - 滚动

    private func scrollIfFollowing(_ proxy: ScrollViewProxy) {
        guard follow.contentGrew() else { return }
        scrollToBottom(proxy, animated: false)
    }

    /// 打开长会话时滚到底部。`LazyVStack` 里的底部锚点要等布局才存在，
    /// 所以补两次延迟滚动；短会话内容不够一屏时 `scrollTo` 是空操作，保持顶对齐。
    private func settleToBottom(_ proxy: ScrollViewProxy) {
        scrollToBottom(proxy, animated: false)
        for delay in [0.12, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                scrollToBottom(proxy, animated: false)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(bottomAnchor, anchor: .bottom)
                }
            } else {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(bottomAnchor, anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private func jumpToBottomButton(_ proxy: ScrollViewProxy) -> some View {
        if follow.showsJumpToBottom {
            Button {
                follow.reset()
                scrollToBottom(proxy, animated: true)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .background(.regularMaterial, in: .circle)
                    .overlay {
                        Circle().strokeBorder(Color.secondary.opacity(0.15))
                    }
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .padding(.bottom, 12)
            .accessibilityLabel("回到底部")
            .transition(.opacity)
        }
    }

    /// iOS 17 的兜底：用底部锚点相对视口的位置算距离。
    /// iOS 18 走 `ScrollDistanceObserver`，两条路径都只驱动 `ScrollFollowController`。
    private func bottomDistance(viewportHeight: CGFloat) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(
                key: BottomDistanceKey.self,
                value: max(0, geometry.frame(in: .named("transcriptScroll")).maxY - viewportHeight)
            )
        }
    }
}

private struct BottomDistanceKey: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = min(value, nextValue())
    }
}

/// 区分「用户滚动」和「布局变化」：只有前者能关闭贴底。
private struct UserScrollPhaseObserver: ViewModifier {
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                let active = phase == .tracking || phase == .interacting || phase == .decelerating
                onChange(active)
            }
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { _ in onChange(true) }
                    .onEnded { _ in onChange(false) }
            )
        }
    }
}

private struct ScrollDistanceObserver: ViewModifier {
    let onChange: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentSize.height - geometry.visibleRect.maxY)
            } action: { _, distance in
                onChange(distance)
            }
        } else {
            content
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
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        Color.secondary.opacity(0.07),
                        in: .rect(cornerRadius: 12)
                    )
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
