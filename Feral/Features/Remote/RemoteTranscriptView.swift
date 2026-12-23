import MarkdownUI
import SwiftUI
import UIKit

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

    @State private var previewImage: RemoteImage?
    /// 点开活动摘要时，用 id 去找当前这一轮，sheet 里的内容能跟流式更新。
    @State private var activityTurnID: String?
    /// 从工具调用里点文件：等 sheet 收掉再打开预览，避免两层 sheet 抢展示。
    @State private var pendingFileToOpen: String?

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
        .sheet(item: $previewImage) { image in
            RemoteImagePreview(image: image)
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
                hidesSubagentTools: supportsSubagentSessions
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
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if !message.images.isEmpty {
                    GeometryReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(message.images) { image in
                                    Button {
                                        if image.data != nil {
                                            previewImage = image
                                        } else {
                                            onLoadImage(message.id, image.id)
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
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(message.files) { file in
                                if file.fileID != nil {
                                    Label(file.name, systemImage: "doc")
                                        .font(.caption)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(.secondary.opacity(0.1), in: .capsule)
                                        .accessibilityLabel("附件 \(file.name)")
                                } else {
                                    Button {
                                        onOpenFile(file.path)
                                    } label: {
                                        Label(file.name, systemImage: "doc.text")
                                            .font(.caption)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 7)
                                            .background(.secondary.opacity(0.1), in: .capsule)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("打开 \(file.name)")
                                }
                            }
                        }
                    }
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.body)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 20))
                }
                if case let .failed(reason) = message.status {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)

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
                // 图片预处理和聊天流一致：块级图片点按才加载，行内图片改链接。
                Markdown(MarkdownContent(MarkdownImagePreprocessor.process(turn.text)))
                    .markdownTheme(
                        turn.isFinished ? FeralMarkdownTheme.theme : FeralMarkdownTheme.streamingTheme
                    )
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

            // 一轮结束后才显示这一行模型信息。
            if turn.isFinished, let label = turnLabel(turn) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("这一轮由 \(label) 完成")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(turn.id)|\(turn.isFinished)|\(isLatestTurn)") {
            if isLatestTurn, turn.isFinished {
                onLoadTurnDocuments(turn)
            }
        }
    }

    private func linkCard(_ url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.host ?? url.absoluteString)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Text(url.absoluteString)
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

/// 一轮回答的「工具调用」：摘要、思考和每个工具的输入输出。
/// 单独放 sheet，展开长内容不会把消息流顶来顶去。
private struct RemoteActivitySheet: View {
    let turn: RemoteTurn
    var hidesSubagentTools = false
    let onOpenFile: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var expandedToolIDs: Set<String> = []

    private var tools: [RemoteTool] {
        hidesSubagentTools ? turn.tools.filter { !$0.isSubagentCall } : turn.tools
    }

    private var summary: String? {
        RemoteActivitySummary.text(tools: tools, reasoningCount: turn.reasoning.count)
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

                    ForEach(Array(turn.reasoning.enumerated()), id: \.offset) { _, text in
                        ReasoningText(text: text)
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

    private func toolRow(_ tool: RemoteTool) -> some View {
        let isExpanded = expandedToolIDs.contains(tool.id)
        return VStack(alignment: .leading, spacing: 6) {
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
                    Image(systemName: Self.icon(tool.status))
                        .foregroundStyle(Self.color(tool.status))
                    Text(tool.name)
                        .font(.caption.weight(.medium))
                    Text(Self.status(tool.status))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
            .accessibilityLabel("\(tool.name) \(Self.status(tool.status))")
            .accessibilityHint(isExpanded ? "收起工具输出" : "展开工具输出")

            if isExpanded {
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
                if let input = tool.input, !input.isEmpty {
                    Text(input)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 8))
                        .textSelection(.enabled)
                }
                if let output = tool.output {
                    Text(output)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                if let diff = tool.diff {
                    Text(diff)
                        .font(.system(.caption2, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 8))
                        .textSelection(.enabled)
                }
            }
        }
        .font(.caption)
    }

    private static func icon(_ status: RemoteTool.Status) -> String {
        switch status {
        case .running: "circle.dotted"
        case .succeeded: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        }
    }

    private static func color(_ status: RemoteTool.Status) -> Color {
        switch status {
        case .running: .orange
        case .succeeded: .green
        case .failed: .red
        }
    }

    private static func status(_ status: RemoteTool.Status) -> String {
        switch status {
        case .running: "运行中"
        case .succeeded: "完成"
        case .failed: "失败"
        }
    }
}

/// 远程用户消息的全屏大图。
private struct RemoteImagePreview: View {
    let image: RemoteImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let data = image.data, let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
            } else {
                Text("这张图片读不出来。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .overlay(alignment: .topTrailing) {
            CloseButton(style: .glass) {
                dismiss()
            }
            .buttonStyle(.plain)
            .tint(.primary)
            .padding(16)
        }
        .statusBarHidden()
    }
}
