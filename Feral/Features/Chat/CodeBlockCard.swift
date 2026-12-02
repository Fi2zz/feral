import MarkdownUI
import SwiftUI
import UIKit

/// 代码块卡片：语言标签 + 复制按钮，内容横向滚动。
///
/// 高亮只在消息落库后做；流式期间用 `highlighting: false` 只显示等宽文本，
/// 避免每个增量都启动一次 Highlightr。
struct CodeBlockCard: View {
    private let language: String?
    private let code: String
    private let highlighting: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var highlighted: AttributedString?
    @State private var didCopy = false

    init(configuration: CodeBlockConfiguration, highlighting: Bool = true) {
        self.language = configuration.language
        self.code = configuration.content
        self.highlighting = highlighting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView(.horizontal, showsIndicators: false) {
                Text(highlighted ?? AttributedString(code))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.12))
        }
        .markdownMargin(top: 0, bottom: 12)
        .task(id: highlightTaskID) {
            guard highlighting else { return }
            highlighted = await CodeHighlightCache.shared.highlighted(
                code: code,
                language: language,
                isDark: colorScheme == .dark
            )
        }
    }

    private var highlightTaskID: String {
        "\(language ?? "")|\(colorScheme == .dark)|\(code)"
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(displayLanguage)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button {
                UIPasteboard.general.string = code
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                didCopy = true
                _Concurrency.Task {
                    try? await _Concurrency.Task.sleep(for: .seconds(1.2))
                    didCopy = false
                }
            } label: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(didCopy ? "已复制" : "复制代码")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var displayLanguage: String {
        guard let language, !language.isEmpty else { return "代码" }
        return language.uppercased()
    }
}
