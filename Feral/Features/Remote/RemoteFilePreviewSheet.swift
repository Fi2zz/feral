import MarkdownUI
import SwiftUI

/// 远程文本文件预览：Markdown 正常渲染，其他文本保持等宽。
struct RemoteFilePreviewSheet: View {
    let path: String
    let text: String?
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    if let text {
                        if RemoteFileTree.isMarkdown(path: path) {
                            Markdown(MarkdownContent(MarkdownImagePreprocessor.process(text)))
                                .markdownTheme(FeralMarkdownTheme.theme)
                                .markdownImageProvider(TapToLoadImageProvider())
                                .markdownInlineImageProvider(PlaceholderInlineImageProvider())
                                .markdownSoftBreakMode(.lineBreak)
                        } else {
                            Text(text)
                                .font(.system(.caption, design: .monospaced))
                        }
                    } else {
                        Text("读取中…")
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
