import FeralSharedUI
import FeralSharedVoice
import FeralSharedCore
import KimiKit
import MarkdownUI
import SwiftUI
import UIKit

private struct PendingTurnFileDiffTarget: Identifiable {
    let id = UUID()
    let turn: RemoteTurn
    let change: KimiTurnFileChange
}

private struct ImageViewerTarget: Identifiable {
    let id = UUID()
    let images: [ViewerImage]
    let initialIndex: Int
}

/// 远程消息流。正文复用现有 Markdown 主题；工具行保持轻量。
struct RemoteTranscriptView: View {
    let messages: [RemoteMessage]
    let isWorking: Bool
    /// 首屏消息还在加载：空消息时显示菊花而不是「等待输出…」。
    var isLoading = false
    /// 点播朗读用；远程没有流式自动播报。
    let speaker: TtsSpeaker
    var models: [RemoteModelInfo] = []
    var onOpenFile: (String) -> Void = { _ in }
    /// 历史图片只有 ref：点按时让上层去拉取。
    var onLoadImage: (String, String) -> Void = { _, _ in }
    /// 当前钉在滚动容器顶部的消息；用于量出它能否滚到顶部。
    var pinnedID: AnyHashable? = nil
    /// OpenCode 开启子代理卡片与过滤；Kimi 保持原普通工具展示。
    var supportsSubagentSessions = false
    var subagentCards: (RemoteTurn) -> [RemoteSubagentCardModel] = { _ in [] }
    var onOpenSubagent: (RemoteSubagentCardModel) -> Void = { _ in }
    /// 已结束轮次产出的文档卡片；默认为空（子代理 sheet 不展示）。
    var turnDocuments: (RemoteTurn) -> [RemoteDocumentFile] = { _ in [] }
    var onLoadTurnDocuments: (RemoteTurn) -> Void = { _ in }
    var onOpenDocument: (RemoteDocumentFile) -> Void = { _ in }
    var onOpenAllFiles: () -> Void = {}
    /// 本轮中断/失败后的「继续」入口（仅 Kimi 状态提供）。
    var continueHint: String? = nil
    var isContinuing = false
    var onContinue: (() -> Void)? = nil
    /// 当前会话根 ID（工具 media 懒加载用；子代理 sheet 传根会话 ID）。
    var sessionID: String? = nil
    /// 用户消息 contextMenu 回调：撤销/引用（nil 时隐藏对应菜单项）。
    var onUndoMessage: ((RemoteMessage) -> Void)? = nil
    var onQuoteMessage: ((String) -> Void)? = nil
    /// 历史非图片附件下载回调（异步驱动行内 spinner）；nil 时 fileID 附件回退 `onOpenFile(file.path)`。
    var onDownloadFile: ((RemoteFileReference) async -> Void)? = nil
    /// 工具 media fileID 带鉴权懒加载；默认不加载（显示占位）。
    var loadToolMedia: (RemoteImageRef) async -> Data? = { _ in nil }
    /// 历史用户图片远端 ref 带鉴权懒加载（统一图片查看器直接取字节）。
    var loadRemoteImageData: ((String, String) async -> Data?)? = nil
    /// Markdown 链接标题卡解析（2.11+ 门控由调用方检查）；nil 保持 host 卡片。
    var resolveLinkMetadata: ((URL) async -> RemoteLinkMetadata?)? = nil
    /// 每轮文件改动状态（Kimi finished 轮）；默认 hidden。
    var turnFilesState: (RemoteTurn) -> RemoteTurnFilesViewState = { _ in .hidden }
    var onLoadTurnFiles: (RemoteTurn) -> Void = { _ in }
    var loadTurnFileDiff: (RemoteTurn, KimiTurnFileChange) async throws -> (lines: [KimiDiffLine], patch: String) = { _, _ in ([], "") }
    /// 「从此轮分叉」（Kimi，传 turn_number）；nil 时隐藏入口。
    var onForkTurn: ((Int) -> Void)? = nil
    /// Kimi 回答赞踩（capabilities.feedback 且托管账号 authenticated）。
    var supportsFeedback = false
    var feedbackState: (RemoteTurn) -> KimiFeedbackState? = { _ in nil }
    var onFeedbackUp: ((RemoteTurn) -> Void)? = nil
    var onFeedbackDown: ((RemoteTurn) -> Void)? = nil

    @State private var viewerTarget: ImageViewerTarget?
    @State private var downloadingFileIDs: Set<String> = []
    @State private var markdownCache = RemoteMarkdownContentCache()
    @State private var pendingTurnFileDiff: PendingTurnFileDiffTarget?
    /// 点开活动摘要时，用 id 去找当前这一轮，sheet 里的内容能跟流式更新。
    @State private var activityTurnID: String?
    /// 从工具调用里点文件：等 sheet 收掉再打开预览，避免两层 sheet 抢展示。
    @State private var pendingFileToOpen: String?
    /// 展开全文的长用户消息 id。
    @State private var expandedUserMessageIDs: Set<String> = []

    private var rows: [RemoteTranscriptEntry] {
        RemoteTranscriptEntry.rows(from: messages)
    }

    private var latestTurnID: String? {
        RemoteTranscriptEntry.latestTurnID(in: rows)
    }

    /// 子代理工具不再混进普通工具摘要和工具 sheet（Kimi 关闭时原样保留）。
    private func activityTools(_ turn: RemoteTurn) -> [RemoteTool] {
        supportsSubagentSessions ? turn.tools.filter { !$0.isSubagentCall } : turn.tools
    }

    private func activitySummary(_ turn: RemoteTurn) -> String? {
        RemoteActivitySummary.text(
            tools: activityTools(turn), reasoningCount: turn.reasoning.count
        )
    }

    private var activityTurn: RemoteTurn? {
        guard let activityTurnID else { return nil }
        for entry in rows {
            if case let .turn(turn) = entry, turn.id == activityTurnID {
                return turn
            }
        }
        return nil
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if messages.isEmpty && isLoading {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在加载会话…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 40)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("正在加载会话")
                .accessibilityIdentifier("remote.transcriptLoading")
            } else if messages.isEmpty && !isWorking {
                Text("等待输出…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 40)
            }

            ForEach(rows) { entry in
                rowView(entry, isLatestTurn: entry.id == latestTurnID)
                    .id(entry.id)
                    .reportingPinnedRow(
                        id: AnyHashable(entry.id),
                        isPinned: pinnedID == AnyHashable(entry.id)
                    )
            }

            if isWorking && !(messages.isEmpty && isLoading) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("电脑上正在工作…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !isWorking, let onContinue, let continueHint {
                TurnContinueBar(
                    hint: continueHint,
                    isLoading: isContinuing,
                    onContinue: onContinue
                )
            }
        }
        .fullScreenCover(item: $pendingTurnFileDiff) { target in
            TurnFileDiffSheet(change: target.change) {
                try await loadTurnFileDiff(target.turn, target.change)
            }
        }
        .fullScreenCover(item: $viewerTarget) { target in
            ImageViewerSheet(
                images: target.images,
                initialIndex: target.initialIndex
            ) { viewerImage in
                guard let fileID = viewerImage.remoteFileID, !fileID.isEmpty else { return nil }
                let sid = viewerImage.sessionID ?? sessionID ?? ""
                return await loadRemoteImageData?(sid, fileID)
            }
        }
        .sheet(
            item: Binding(
                get: { activityTurn },
                set: { if $0 == nil { activityTurnID = nil } }
            ),
            onDismiss: {
                guard let file = pendingFileToOpen else { return }
                pendingFileToOpen = nil
                onOpenFile(file)
            }
        ) { turn in
            RemoteActivitySheet(
                turn: turn,
                hidesSubagentTools: supportsSubagentSessions,
                rootSessionID: sessionID,
                loadMedia: loadToolMedia
            ) { file in
                pendingFileToOpen = file
                activityTurnID = nil
            }
        }
    }

    @ViewBuilder
    private func rowView(_ entry: RemoteTranscriptEntry, isLatestTurn: Bool) -> some View {
        switch entry {
        case let .message(message):
            messageRow(message)
        case let .turn(turn):
            turnRow(turn, isLatestTurn: isLatestTurn)
        }
    }

    @ViewBuilder
    private func messageRow(_ message: RemoteMessage) -> some View {
        let hint = message.kindHint ?? ""
        switch hint {
        case "fork_boundary":
            ForkBoundaryRow(text: message.text)
        case "goal_continuation":
            GoalContinuationChip()
        case "compaction":
            CompactionCardView(message: message)
        case "notification":
            NotificationCardView(message: message)
        case "cron":
            CronTriggerCardView(message: message)
        case "error":
            ErrorBannerCard(message: message)
        case "notify_user":
            NotifyUserCard(message: message)
        default:
            if message.role == .system, Self.isErrorLikeSystem(message) {
                ErrorBannerCard(message: message)
            } else {
                roleRow(message)
            }
        }
    }

    private static func isErrorLikeSystem(_ message: RemoteMessage) -> Bool {
        if message.severity?.lowercased() == "error" { return true }
        if case .failed = message.status { return true }
        return false
    }

    @ViewBuilder
    private func roleRow(_ message: RemoteMessage) -> some View {
        switch message.role {
        case .user:
            userMessageRow(message)

        case .assistant:
            EmptyView()

        case .shell:
            Text(message.text)
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 12))
                .textSelection(.enabled)

        case .system:
            Text(message.text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func userMessageRow(_ message: RemoteMessage) -> some View {
        let isExpanded = expandedUserMessageIDs.contains(message.id)
        let isLong = RemoteToolPresentation.isLongUserText(message.text)
        VStack(alignment: .trailing, spacing: 6) {
            if !message.badges.isEmpty || message.skillBadge != nil {
                userBadgeRow(message)
            }
            if !message.images.isEmpty {
                GeometryReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(message.images.enumerated()), id: \.offset) { index, image in
                                Button {
                                    if image.data == nil, loadRemoteImageData == nil {
                                        onLoadImage(message.id, image.id)
                                    } else {
                                        viewerTarget = ImageViewerTarget(
                                            images: ViewerImage.from(
                                                remoteImages: message.images,
                                                fallbackSessionID: sessionID
                                            ),
                                            initialIndex: index
                                        )
                                    }
                                } label: {
                                    imageThumbnail(image)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("查看图片")
                            }
                        }
                        .frame(minWidth: proxy.size.width, alignment: .trailing)
                    }
                }
                .frame(height: 150)
            }
            if !message.files.isEmpty {
                fileChips(message)
            }
            if !message.text.isEmpty {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(message.text)
                        .font(.body)
                        .lineLimit(isExpanded || !isLong ? nil : 10)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 20))
                        .contextMenu {
                            messageContextMenu(message)
                        }
                    if isLong {
                        Button(isExpanded ? "收起" : "展开全文") {
                            withAnimation(.snappy(duration: 0.18)) {
                                if isExpanded {
                                    expandedUserMessageIDs.remove(message.id)
                                } else {
                                    expandedUserMessageIDs.insert(message.id)
                                }
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .accessibilityIdentifier("remote.user.expand.\(message.id)")
                    }
                }
            }
            if case let .failed(reason) = message.status {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func userBadgeRow(_ message: RemoteMessage) -> some View {
        var badges = message.badges
        if let skill = message.skillBadge, !skill.isEmpty {
            let chip = "Skill · \(skill)"
            if !badges.contains(chip) && !badges.contains(skill) {
                badges.append(chip)
            }
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(badges, id: \.self) { badge in
                    MessageBadgeChip(
                        text: badge,
                        tint: badge == "插话" ? Color.accentColor : Color.secondary
                    )
                }
            }
        }
    }

    private func fileChips(_ message: RemoteMessage) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                // 用枚举 offset 作为身份：重复附件 / 空 fileID 也不会触发 ForEach 重复 id 崩溃。
                ForEach(Array(message.files.enumerated()), id: \.offset) { index, file in
                    let key = "\(message.id)#\(index)"
                    let isDownloading = downloadingFileIDs.contains(key)
                    Button {
                        openFileChip(file, key: key)
                    } label: {
                        HStack(spacing: 4) {
                            if isDownloading {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: file.fileID != nil ? "doc" : "doc.text")
                            }
                            Text(
                                file.name.isEmpty
                                    ? (file.path as NSString).lastPathComponent
                                    : file.name
                            )
                            .lineLimit(1)
                        }
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.secondary.opacity(0.1), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .disabled(isDownloading)
                    .accessibilityLabel(file.fileID != nil ? "下载附件 \(file.name)" : "打开 \(file.name)")
                }
            }
        }
    }

    private func openFileChip(_ file: RemoteFileReference, key: String) {
        if let fileID = file.fileID, !fileID.isEmpty {
            if let onDownloadFile {
                guard !downloadingFileIDs.contains(key) else { return }
                downloadingFileIDs.insert(key)
                _Concurrency.Task { @MainActor in
                    await onDownloadFile(file)
                    downloadingFileIDs.remove(key)
                }
            } else if !file.path.isEmpty {
                onOpenFile(file.path)
            }
        } else if !file.path.isEmpty {
            onOpenFile(file.path)
        }
    }

    @ViewBuilder
    private func messageContextMenu(_ message: RemoteMessage) -> some View {
        Button {
            UIPasteboard.general.string = message.text
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } label: {
            Label("复制", systemImage: "doc.on.doc")
        }
        if let onQuoteMessage {
            Button {
                onQuoteMessage(message.text)
            } label: {
                Label("引用到输入框", systemImage: "quote.opening")
            }
        }
        if let turnNumber = message.turnNumber, let onForkTurn {
            Button {
                onForkTurn(turnNumber)
            } label: {
                Label("从此轮分叉", systemImage: "arrow.triangle.branch")
            }
            .accessibilityIdentifier("remote.user.forkTurn")
        }
        if message.canUndo,
           message.sourceTurnID != nil,
           let onUndoMessage {
            Divider()
            Button(role: .destructive) {
                onUndoMessage(message)
            } label: {
                Label("撤回从这里开始（Undo）…", systemImage: "arrow.uturn.backward")
            }
        }
    }

    /// 一整轮回答：子代理卡片 + 一行活动摘要 + 正文 + 最新一轮的产出文档；摘要点开进底部 sheet，消息流不位移。
    private func turnRow(_ turn: RemoteTurn, isLatestTurn: Bool) -> some View {
        let documents = isLatestTurn && turn.isFinished ? turnDocuments(turn) : []
        return VStack(alignment: .leading, spacing: 10) {
            if supportsSubagentSessions {
                let cards = subagentCards(turn)
                ForEach(cards) { card in
                    RemoteSubagentCardView(card: card, onOpen: onOpenSubagent)
                }
            }

            if let summary = activitySummary(turn) {
                activityButton(turn: turn, summary: summary)
            }

            if !turn.text.isEmpty {
                // 这一轮还没结束时用流式主题：不逐增量高亮，也不渲染 Mermaid。
                // 图片预处理和聊天流一致：块级图片点按才加载，行内图片改链接；解析结果走 LRU 缓存。
                let markdownContent = markdownCache.content(id: turn.id, source: turn.text)
                Markdown(markdownContent)
                    .markdownTheme(
                        turn.isFinished ? FeralMarkdownTheme.theme : FeralMarkdownTheme.streamingTheme
                    )
                    .markdownImageProvider(TapToLoadImageProvider())
                    .markdownInlineImageProvider(PlaceholderInlineImageProvider())
                    .markdownSoftBreakMode(.lineBreak)
                if let url = Self.firstURL(in: turn.text) {
                    linkCard(url)
                }
                // 和聊天流一致：正文吐完才出现朗读 / 复制。
                if turn.isFinished {
                    HStack(spacing: 8) {
                        MessageSpeechButton(
                            speaker: speaker,
                            item: TtsSpeechItem(id: turn.id, text: turn.text)
                        )
                        MessageCopyButton(text: turn.text, accessibilityID: "remote.copy.\(turn.id)")
                    }
                }
            }

            if !documents.isEmpty {
                RemoteTurnDocumentsView(
                    documents: documents,
                    onPreview: onOpenDocument,
                    onOpenAllFiles: onOpenAllFiles
                )
            }

            if turn.isFinished {
                let filesState = turnFilesState(turn)
                if filesState != .hidden, filesState != .empty {
                    RemoteTurnFilesSummaryView(
                        state: filesState,
                        onLoad: { onLoadTurnFiles(turn) },
                        onSelect: { change in
                            pendingTurnFileDiff = PendingTurnFileDiffTarget(
                                turn: turn, change: change
                            )
                        }
                    )
                    .contextMenu {
                        turnForkMenu(turn)
                    }
                }
            }

            // 一轮结束后才显示这一行模型信息；token 用量小字在下方。
            if turn.isFinished || turn.tokenUsageText != nil {
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        if turn.isFinished, let label = turnLabel(turn) {
                            Text(label)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .accessibilityLabel("这一轮由 \(label) 完成")
                        }
                        if let usage = turn.tokenUsageText {
                            Text(usage)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .textSelection(.enabled)
                                .accessibilityLabel("本轮 token 用量 \(usage)")
                                .accessibilityIdentifier("remote.turnUsage.\(turn.id)")
                        }
                    }
                    Spacer(minLength: 0)
                    if turn.isFinished, supportsFeedback {
                        let state = feedbackState(turn)
                        HStack(spacing: 2) {
                            Button {
                                onFeedbackUp?(turn)
                            } label: {
                                Image(systemName: state?.rating == "up"
                                      ? "hand.thumbsup.fill" : "hand.thumbsup")
                                    .font(.caption)
                                    .foregroundStyle(state?.rating == "up"
                                        ? Color.accentColor : Color.secondary)
                                    .frame(width: 32, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(state?.rating == "up" ? "取消赞" : "赞")
                            .accessibilityIdentifier("remote.feedback.up.\(turn.id)")
                            Button {
                                onFeedbackDown?(turn)
                            } label: {
                                Image(systemName: state?.rating == "down"
                                      ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                                    .font(.caption)
                                    .foregroundStyle(state?.rating == "down"
                                        ? Color.red : Color.secondary)
                                    .frame(width: 32, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(state?.rating == "down" ? "取消踩" : "踩")
                            .accessibilityIdentifier("remote.feedback.down.\(turn.id)")
                        }
                    }
                    if turn.isFinished, turn.turnNumber != nil, onForkTurn != nil {
                        Menu {
                            turnForkMenu(turn)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 28)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("本轮操作")
                        .accessibilityIdentifier("remote.turnMenu.\(turn.id)")
                    }
                }
                .contextMenu {
                    turnForkMenu(turn)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(turn.id)|\(turn.isFinished)|\(isLatestTurn)") {
            if isLatestTurn, turn.isFinished {
                onLoadTurnDocuments(turn)
            }
        }
    }

    @ViewBuilder
    private func turnForkMenu(_ turn: RemoteTurn) -> some View {
        if let turnNumber = turn.turnNumber, let onForkTurn {
            Button {
                onForkTurn(turnNumber)
            } label: {
                Label("从此轮分叉", systemImage: "arrow.triangle.branch")
            }
            .accessibilityIdentifier("remote.turn.fork.\(turn.id)")
        }
    }

    private func linkCard(_ url: URL) -> some View {
        RemoteLinkCard(url: url, resolveMetadata: resolveLinkMetadata)
    }

    /// 思考和工具聚合成一行；点开是底部 sheet，消息流本身不位移。
    private func activityButton(turn: RemoteTurn, summary: String) -> some View {
        Button {
            activityTurnID = turn.id
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "ellipsis")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(summary)
        .accessibilityHint("打开工具调用")
    }

    private func turnLabel(_ turn: RemoteTurn) -> String? {
        RemoteTurnLabel.text(
            agent: turn.agent,
            model: RemoteTurnLabel.modelName(turn.model, models: models),
            durationMilliseconds: turn.durationMilliseconds
        )
    }

    private func imageThumbnail(_ image: RemoteImage) -> some View {
        Group {
            if let data = image.data, let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 150, height: 150)
        .background(.secondary.opacity(0.08))
        .clipShape(.rect(cornerRadius: 14))
    }

    private static func firstURL(in text: String) -> URL? {
        LinkDetector.firstURL(in: text)
    }
}

/// 链接卡：先秒开 host 卡片，2.11+ 拉到 title/siteName 后无闪烁替换；失败保持原样。
private struct RemoteLinkCard: View {
    let url: URL
    let resolveMetadata: ((URL) async -> RemoteLinkMetadata?)?
    @State private var resolvedTitle: String?
    @State private var resolvedSiteName: String?

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                VStack(alignment: .leading, spacing: 1) {
                    Text(displayTitle)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Text(displaySubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .task(id: url.absoluteString) {
            guard resolvedTitle == nil, let resolveMetadata else { return }
            guard let metadata = await resolveMetadata(url) else { return }
            guard let title = metadata.title?
                .trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
            else { return }
            resolvedTitle = title
            let site = metadata.siteName?.trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedSiteName = (site?.isEmpty ?? true) ? nil : site
        }
    }

    private var displayTitle: String {
        if let resolvedTitle { return resolvedTitle }
        return url.host ?? url.absoluteString
    }

    private var displaySubtitle: String {
        if resolvedTitle != nil {
            return resolvedSiteName ?? url.host ?? url.absoluteString
        }
        return url.absoluteString
    }
}

/// 一轮回答的「工具调用」：摘要、折叠思考、每个工具的富输入输出与媒体。
/// 单独放 sheet，展开长内容不会把消息流顶来顶去。
private struct RemoteActivitySheet: View {
    let turn: RemoteTurn
    var hidesSubagentTools = false
    var rootSessionID: String? = nil
    var loadMedia: (RemoteImageRef) async -> Data? = { _ in nil }
    let onOpenFile: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var expandedToolIDs: Set<String> = []
    @State private var expandedReasoningIndices: Set<Int> = []

    private var tools: [RemoteTool] {
        hidesSubagentTools ? turn.tools.filter { !$0.isSubagentCall } : turn.tools
    }

    private var summary: String? {
        RemoteActivitySummary.text(tools: tools, reasoningCount: turn.reasoning.count)
    }

    private var allReasoningExpanded: Bool {
        !turn.reasoning.isEmpty && expandedReasoningIndices.count >= turn.reasoning.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let summary {
                        Text(summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !turn.reasoning.isEmpty {
                        reasoningSection
                    }

                    ForEach(tools) { tool in
                        toolRow(tool)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .background(FeralTheme.chatBackground)
            .navigationTitle("工具调用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var reasoningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "brain")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("思考过程")
                    .font(.caption.weight(.medium))
                Spacer(minLength: 8)
                Button(allReasoningExpanded ? "全部收起" : "全部展开") {
                    if allReasoningExpanded {
                        expandedReasoningIndices.removeAll()
                    } else {
                        expandedReasoningIndices = Set(turn.reasoning.indices)
                    }
                }
                .font(.caption2.weight(.semibold))
                .accessibilityIdentifier("remote.activity.reasoning.toggleAll")
            }
            ForEach(Array(turn.reasoning.enumerated()), id: \.offset) { index, text in
                let isExpanded = expandedReasoningIndices.contains(index)
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            if isExpanded {
                                expandedReasoningIndices.remove(index)
                            } else {
                                expandedReasoningIndices.insert(index)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            Text(reasoningBlockTitle(index: index))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(reasoningBlockTitle(index: index))
                    if isExpanded {
                        ReasoningText(text: text)
                    }
                }
            }
        }
    }

    private func reasoningBlockTitle(index: Int) -> String {
        if turn.reasoning.count <= 1 {
            return RemoteToolPresentation.reasoningTitle(
                durationMilliseconds: turn.reasoningDurationMilliseconds
            )
        }
        return "思考过程 \(index + 1)/\(turn.reasoning.count)"
    }

    private func toolRow(_ tool: RemoteTool) -> some View {
        let isExpanded = expandedToolIDs.contains(tool.id)
        let statusText = RemoteToolPresentation.statusLabel(tool)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.18)) {
                    if isExpanded {
                        expandedToolIDs.remove(tool.id)
                    } else {
                        expandedToolIDs.insert(tool.id)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: toolIcon(tool))
                        .foregroundStyle(toolColor(tool))
                    Text(tool.name)
                        .font(.caption.weight(.medium))
                    Text(statusText)
                        .font(.caption2)
                        .foregroundStyle(
                            RemoteToolPresentation.isInterrupted(tool)
                                || RemoteToolPresentation.isAwaitingApproval(tool)
                                ? toolColor(tool) : Color.secondary
                        )
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(tool.name) \(statusText)")
            .accessibilityHint(isExpanded ? "收起工具输出" : "展开工具输出")

            if isExpanded {
                toolDetails(tool)
            }
        }
        .font(.caption)
    }

    private func toolDetails(_ tool: RemoteTool) -> some View {
        let prefix = "remote.tool.\(tool.id)"
        return VStack(alignment: .leading, spacing: 8) {
            if RemoteToolPresentation.isAwaitingApproval(tool)
                || RemoteToolPresentation.isInterrupted(tool) {
                HStack(spacing: 6) {
                    if RemoteToolPresentation.isAwaitingApproval(tool) {
                        RemoteToolStatusCapsule(
                            title: "等待审批", systemImage: "hourglass", color: .orange
                        )
                    }
                    if RemoteToolPresentation.isInterrupted(tool) {
                        RemoteToolStatusCapsule(
                            title: "已中断", systemImage: "pause.circle", color: .orange
                        )
                    }
                }
            }
            if !tool.files.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(tool.files, id: \.self) { file in
                        Button {
                            onOpenFile(file)
                        } label: {
                            Label(file, systemImage: "doc.text")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let note = tool.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let skillName = tool.skillName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !skillName.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Skill · \(skillName)", systemImage: "wand.and.stars")
                        .font(.caption.weight(.semibold))
                    if let args = tool.skillArgs?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !args.isEmpty {
                        RemoteToolTextBlock(
                            title: "参数", text: args, maxHeight: 120,
                            accessibilityPrefix: "\(prefix).skillArgs"
                        )
                    }
                }
            }
            if let errorText = tool.errorText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !errorText.isEmpty {
                RemoteToolTextBlock(
                    title: "错误输出", text: tool.errorText ?? errorText,
                    maxHeight: 180, isError: true,
                    accessibilityPrefix: "\(prefix).error"
                )
            }
            if let input = tool.input, !input.isEmpty {
                RemoteToolTextBlock(
                    title: "输入", text: input, maxHeight: 240,
                    accessibilityPrefix: "\(prefix).input"
                )
            }
            if let writeContent = tool.writeContent, !writeContent.isEmpty {
                RemoteToolTextBlock(
                    title: "写入内容", text: writeContent, maxHeight: 240,
                    accessibilityPrefix: "\(prefix).write"
                )
            }
            if let output = tool.output, !output.isEmpty {
                RemoteToolTextBlock(
                    title: "输出", text: tool.output ?? output, maxHeight: 240,
                    accessibilityPrefix: "\(prefix).output"
                )
            }
            if let diff = tool.diff, !diff.isEmpty {
                RemoteToolDiffBlock(
                    diff: diff, accessibilityPrefix: "\(prefix).diff"
                )
            }
            if let todos = tool.todoItems, !todos.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("任务清单")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    RemoteToolChecklistView(items: todos)
                }
            }
            if let oauth = tool.mcpOAuthURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !oauth.isEmpty {
                RemoteOAuthLinkSection(urlString: tool.mcpOAuthURL ?? oauth)
            }
            if !tool.media.isEmpty {
                RemoteToolMediaStrip(
                    media: tool.media, toolID: tool.id,
                    rootSessionID: rootSessionID, loadMedia: loadMedia
                )
            }
        }
    }

    private func toolIcon(_ tool: RemoteTool) -> String {
        if RemoteToolPresentation.isInterrupted(tool) { return "pause.circle.fill" }
        if RemoteToolPresentation.isAwaitingApproval(tool) { return "hourglass.circle.fill" }
        switch tool.status {
        case .running: return "circle.dotted"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private func toolColor(_ tool: RemoteTool) -> Color {
        if RemoteToolPresentation.isInterrupted(tool)
            || RemoteToolPresentation.isAwaitingApproval(tool) {
            return .orange
        }
        switch tool.status {
        case .running: return .orange
        case .succeeded: return .green
        case .failed: return .red
        }
    }
}
