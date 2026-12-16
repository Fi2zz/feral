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

/// 远程文本文件预览：Markdown 正常渲染，其他文本保持等宽。
struct RemoteFilePreviewSheet: View {
    let path: String
    let content: RemoteFilePreviewContent
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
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
                        Text(text)
                            .font(.system(.caption, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
