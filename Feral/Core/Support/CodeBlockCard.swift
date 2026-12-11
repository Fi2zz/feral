import MarkdownUI
import SwiftUI
import UIKit

/// 代码块卡片：语言标签 + 复制按钮，内容横向滚动。
///
/// 高亮只在消息落库后做；流式期间用 `highlighting: false` 只显示等宽文本，
/// 避免每个增量都启动一次 Highlightr。`mermaid` 围栏在 `diagrams` 打开时
/// 渲染成图表，流式期间关掉，避免每个增量都重新渲染一张图。
struct CodeBlockCard: View {
    private let language: String?
    private let code: String
    private let highlighting: Bool
    private let diagrams: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var highlightVersion = 0
    @State private var didCopy = false
    @State private var diagram: UIImage?
    @State private var diagramFailed = false

    init(
        configuration: CodeBlockConfiguration,
        highlighting: Bool = true,
        diagrams: Bool = true
    ) {
        self.language = configuration.language
        self.code = configuration.content
        self.highlighting = highlighting
        self.diagrams = diagrams
    }

    var body: some View {
        Group {
            if mermaidSource != nil {
                if let diagram {
                    diagramImage(diagram)
                } else if diagramFailed {
                    codeCard
                } else {
                    diagramPlaceholder
                }
            } else {
                codeCard
            }
        }
        .markdownMargin(top: 0, bottom: 12)
        .task(id: mermaidTaskID) {
            guard let mermaidSource else { return }
            let isDark = colorScheme == .dark
            if let cached = MermaidCache.shared.cached(source: mermaidSource, isDark: isDark) {
                diagram = cached
                diagramFailed = false
                return
            }
            diagram = nil
            diagramFailed = false
            if let rendered = await MermaidCache.shared.image(source: mermaidSource, isDark: isDark) {
                diagram = rendered
            } else {
                diagramFailed = true
            }
        }
    }

    private var mermaidSource: String? {
        guard diagrams else { return nil }
        return MermaidSyntax.source(language: language, content: code)
    }

    private var mermaidTaskID: Int {
        var hasher = Hasher()
        hasher.combine(colorScheme == .dark)
        hasher.combine(mermaidSource)
        return hasher.finalize()
    }

    /// 图片本身带着和卡片一致的底色，圆角只在显示时裁。
    private func diagramImage(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity)
            .clipShape(.rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.secondary.opacity(0.12))
            }
            .accessibilityLabel("Mermaid 图表")
    }

    private var diagramPlaceholder: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在渲染 Mermaid 图表…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 120)
        .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.12))
        }
    }

    private var codeCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView(.horizontal, showsIndicators: false) {
                Text(displayCode)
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
        .task(id: highlightTaskID) {
            guard highlighting else { return }
            let isDark = colorScheme == .dark
            guard CodeHighlightCache.shared.cached(
                code: code,
                language: language,
                isDark: isDark
            ) == nil else { return }
            _ = await CodeHighlightCache.shared.highlighted(
                code: code,
                language: language,
                isDark: isDark
            )
            highlightVersion += 1
        }
    }

    /// 先读缓存再等高亮：滚动回来或切回本页时不会先闪一下纯文本。
    private var displayCode: AttributedString {
        _ = highlightVersion
        guard highlighting,
              let cached = CodeHighlightCache.shared.cached(
                  code: code,
                  language: language,
                  isDark: colorScheme == .dark
              )
        else {
            return AttributedString(code)
        }
        return cached
    }

    private var highlightTaskID: Int {
        var hasher = Hasher()
        hasher.combine(language)
        hasher.combine(code)
        hasher.combine(colorScheme == .dark)
        return hasher.finalize()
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
