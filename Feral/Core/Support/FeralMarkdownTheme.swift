import MarkdownUI
import SwiftUI

/// 聊天流里的 Markdown 观感：系统字体、原生间距、卡片化代码块与表格。
enum FeralMarkdownTheme {
    /// 已落库消息：代码块带高亮与复制按钮。
    static let theme: Theme = base
        .codeBlock { configuration in
            CodeBlockCard(configuration: configuration)
        }

    /// 流式消息：代码块只显示纯文本，等落库后再换回带高亮和 Mermaid 的主题。
    static let streamingTheme: Theme = base
        .codeBlock { configuration in
            CodeBlockCard(configuration: configuration, highlighting: false, diagrams: false)
        }

    private static let base: Theme = Theme.basic
        .text {
            FontSize(.em(1.03))
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.22))
                .markdownMargin(top: 0, bottom: 14)
        }
        .heading1 { configuration in
            configuration.label
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.5))
                }
                .markdownMargin(top: 18, bottom: 8)
        }
        .heading2 { configuration in
            configuration.label
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.25))
                }
                .markdownMargin(top: 16, bottom: 6)
        }
        .heading3 { configuration in
            configuration.label
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.1))
                }
                .markdownMargin(top: 14, bottom: 6)
        }
        .blockquote { configuration in
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.secondary.opacity(0.3))
                    .frame(width: 3)
                configuration.label
                    .markdownTextStyle {
                        ForegroundColor(Color.secondary)
                    }
            }
            .fixedSize(horizontal: false, vertical: true)
            .markdownMargin(top: 0, bottom: 12)
        }
        .listItem { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.18))
                .markdownMargin(top: 6)
        }
        .table { configuration in
            ScrollView(.horizontal, showsIndicators: true) {
                configuration.label
                    .markdownTableBorderStyle(
                        TableBorderStyle(color: Color.secondary.opacity(0.25), width: 0.5)
                    )
                    .markdownTableBackgroundStyle(
                        .alternatingRows(
                            Color.clear,
                            Color.secondary.opacity(0.06),
                            header: Color.secondary.opacity(0.1)
                        )
                    )
            }
            .markdownMargin(top: 0, bottom: 12)
            .contextMenu {
                Button {
                    MarkdownTableCopy.copyMarkdown(configuration.content)
                } label: {
                    Label("复制 Markdown 表格", systemImage: "tablecells")
                }
                Button {
                    MarkdownTableCopy.copyTable(configuration.content)
                } label: {
                    Label("复制为表格（可粘贴到表格软件）", systemImage: "doc.on.clipboard")
                }
            }
        }
        .tableCell { configuration in
            if configuration.row == 0 {
                configuration.label
                    .markdownTextStyle {
                        FontSize(.em(0.92))
                        FontWeight(.semibold)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
            } else {
                configuration.label
                    .markdownTextStyle {
                        FontSize(.em(0.92))
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
            }
        }
        .thematicBreak {
            Divider()
                .markdownMargin(top: 14, bottom: 14)
        }
}
