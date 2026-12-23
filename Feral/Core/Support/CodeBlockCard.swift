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
    @State private var wrapLines = false
    @State private var plainText = false
    @State private var showsDiagramViewer = false
    @State private var shareFile: CodeBlockShareFile?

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
        .fullScreenCover(isPresented: $showsDiagramViewer) {
            if let diagram, let data = diagram.pngData() {
                ImageViewerSheet(
                    images: [ViewerImage(
                        id: "mermaid-diagram", localData: data, filename: "mermaid.png"
                    )],
                    copyText: code,
                    copyButtonTitle: "复制源码"
                )
            }
        }
        .sheet(item: $shareFile) { item in
            RemoteShareSheet(items: [item.url])
        }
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

    /// 图片本身带着和卡片一致的底色，圆角只在显示时裁；点按进入全屏缩放（可复制源码）。
    private func diagramImage(_ image: UIImage) -> some View {
        Button {
            showsDiagramViewer = true
        } label: {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(.rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.secondary.opacity(0.12))
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mermaid 图表")
        .accessibilityHint("点按全屏查看")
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
            Group {
                if wrapLines {
                    ScrollView(.vertical, showsIndicators: true) {
                        codeText
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 360)
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        codeText
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                }
            }
        }
        .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.12))
        }
        .task(id: highlightTaskID) {
            guard highlighting, !plainText else { return }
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

    private var codeText: some View {
        Text(plainText ? AttributedString(code) : displayCode)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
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
        hasher.combine(plainText)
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

            Menu {
                Toggle("自动换行", isOn: $wrapLines)
                Toggle("纯文本", isOn: $plainText)
                Divider()
                Button {
                    shareAsFile()
                } label: {
                    Label("分享为文件", systemImage: "square.and.arrow.up")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .contentShape(.rect)
            }
            .accessibilityLabel("代码块更多操作")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func shareAsFile() {
        do {
            let url = try Self.makeShareFile(code: code, language: language)
            shareFile = CodeBlockShareFile(url: url)
        } catch {
            // 写临时文件失败时静默忽略，不打断阅读。
        }
    }

    static func shareFileExtension(for language: String?) -> String {
        switch language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "" {
        case "swift": return "swift"
        case "python", "py": return "py"
        case "javascript", "js", "jsx": return "js"
        case "typescript", "ts", "tsx": return "ts"
        case "json": return "json"
        case "markdown", "md": return "md"
        default: return "txt"
        }
    }

    static func makeShareFile(code: String, language: String?) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-code-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(
            "snippet.\(shareFileExtension(for: language))"
        )
        try Data(code.utf8).write(to: url, options: .atomic)
        return url
    }

    private var displayLanguage: String {
        guard let language, !language.isEmpty else { return "代码" }
        return language.uppercased()
    }
}

private struct CodeBlockShareFile: Identifiable {
    let id = UUID()
    let url: URL
}
