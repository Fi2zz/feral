import MarkdownUI
import UIKit
import UniformTypeIdentifiers

/// Markdown 表格复制纯函数：Markdown 源码、富文本 HTML 与纯文本。
enum MarkdownTableCopy {
    struct Payload: Equatable {
        let markdown: String
        let html: String
        let plainText: String
    }

    static func payload(for content: MarkdownContent) -> Payload {
        Payload(
            markdown: content.renderMarkdown(),
            html: content.renderHTML(),
            plainText: content.renderPlainText()
        )
    }

    static func copyMarkdown(_ content: MarkdownContent, pasteboard: UIPasteboard = .general) {
        pasteboard.string = payload(for: content).markdown
    }

    static func copyTable(_ content: MarkdownContent, pasteboard: UIPasteboard = .general) {
        let payload = payload(for: content)
        pasteboard.setItems(
            [[
                UTType.html.identifier: payload.html,
                UTType.plainText.identifier: payload.plainText,
            ]],
            options: [:]
        )
    }
}
