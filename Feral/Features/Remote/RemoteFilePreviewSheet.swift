import FeralSharedUI
import FeralSharedCore
import MarkdownUI
import SwiftUI

/// 预览内容状态：读取失败单独建模，错误文案不会被当作 Markdown 渲染。
enum RemoteFilePreviewContent: Equatable {
    case loading
    case text(String)
    case failure(String)
}

/// 预览最终呈现方式。
enum RemoteFilePreviewMode: Equatable {
    case loading
    case markdown(String)
    case plainText(String)
}

extension RemoteFilePreviewContent {
    func mode(forPath path: String) -> RemoteFilePreviewMode {
        switch self {
        case .loading:
            return .loading
        case .failure(let message):
            return .plainText(message)
        case .text(let text):
            return RemoteFileTree.isMarkdown(path: path) ? .markdown(text) : .plainText(text)
        }
    }
}

/// 一次预览请求；同一路径保持同一身份，异步内容更新时 sheet 不重建。
struct RemoteFilePreviewRequest: Identifiable {
    let path: String
    var id: String { path }
}

/// 远程文本文件预览：Markdown 正常渲染，其他文本保持等宽；
/// 支持「仅显示前 2 MB」截断提示 + 下载完整文件、以及搜索命中的行号标注。
struct RemoteFilePreviewSheet: View {
    let path: String
    let content: RemoteFilePreviewContent
    let isTruncated: Bool
    let focusLine: Int?
    let onDownloadFull: (() -> Void)?
    let onClose: () -> Void

    init(
        path: String,
        content: RemoteFilePreviewContent,
        isTruncated: Bool = false,
        focusLine: Int? = nil,
        onDownloadFull: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.path = path
        self.content = content
        self.isTruncated = isTruncated
        self.focusLine = focusLine
        self.onDownloadFull = onDownloadFull
        self.onClose = onClose
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if isTruncated {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.badge.ellipsis")
                                .foregroundStyle(.orange)
                            Text("文件较大，仅显示前 2 MB")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            if let onDownloadFull {
                                Button("下载完整文件") {
                                    onDownloadFull()
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("remote.filePreview.downloadFull")
                            }
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }
                    if let focusLine {
                        Label("第 \(focusLine) 行", systemImage: "text.line.first.and.arrowtriangle.forward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.secondary.opacity(0.08), in: Capsule())
                            .accessibilityIdentifier("remote.filePreview.line")
                    }
                    Group {
                        switch content.mode(forPath: path) {
                        case .loading:
                            Text("读取中…")
                                .font(.system(.caption, design: .monospaced))
                        case .markdown(let text):
                            Markdown(MarkdownContent(MarkdownImagePreprocessor.process(text)))
                                .markdownTheme(FeralMarkdownTheme.theme)
                                .markdownImageProvider(TapToLoadImageProvider())
                                .markdownInlineImageProvider(PlaceholderInlineImageProvider())
                                .markdownSoftBreakMode(.lineBreak)
                        case .plainText(let text):
                            if let focusLine {
                                RemoteFilePreviewLinesView(text: text, focusLine: focusLine)
                            } else {
                                Text(text)
                                    .font(.system(.caption, design: .monospaced))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                guard let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" else {
                    return .discarded
                }
                return .systemAction
            })
            .navigationTitle(path)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { onClose() }
                }
            }
        }
    }
}

/// 搜索命中预览：等宽行号 + 目标行高亮并自动滚到附近。
private struct RemoteFilePreviewLinesView: View {
    let text: String
    let focusLine: Int

    var body: some View {
        let lines = text.components(separatedBy: "\n")
        ScrollViewReader { proxy in
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    let number = index + 1
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(number)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .frame(width: 40, alignment: .trailing)
                        Text(line.isEmpty ? " " : line)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 1)
                    .background(
                        number == focusLine ? Color.accentColor.opacity(0.16) : Color.clear
                    )
                    .id(number)
                }
            }
            .onAppear {
                if focusLine > 0 {
                    proxy.scrollTo(focusLine, anchor: .center)
                }
            }
        }
    }
}
