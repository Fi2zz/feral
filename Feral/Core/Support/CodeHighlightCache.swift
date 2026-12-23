import Foundation
import Highlightr

/// 代码高亮结果缓存。
///
/// Highlightr 把主题色和字体都烤进 `NSAttributedString`，所以 key 里必须带深浅色；
/// 字体属性在返回前统一去掉，字号交给主题的等宽字体跟随 Dynamic Type。
@MainActor
final class CodeHighlightCache {
    /// 超过这个长度就不高亮：JavaScriptCore 解析和着色会明显拖慢滚动。
    static let maxCodeLength = 8_000

    private struct Key: Hashable {
        let code: String
        let language: String?
        let isDark: Bool
    }

    static let shared = CodeHighlightCache()

    /// 一个长会话里代码块可能很多；只留最近用过的，避免缓存无限长。
    private static let maxEntries = 64

    private var storage: [Key: AttributedString] = [:]
    private var order: [Key] = []
    private let highlight: (String, String?, Bool) async -> AttributedString?

    init(
        highlight: @escaping (String, String?, Bool) async -> AttributedString? =
            CodeHighlightCache.highlightWithHighlightr
    ) {
        self.highlight = highlight
    }

    func cached(code: String, language: String?, isDark: Bool) -> AttributedString? {
        storage[Key(code: code, language: language, isDark: isDark)]
    }

    func highlighted(code: String, language: String?, isDark: Bool) async -> AttributedString? {
        let key = Key(code: code, language: language, isDark: isDark)
        if let cached = storage[key] { return cached }
        guard code.count <= Self.maxCodeLength else { return nil }
        guard let value = await highlight(code, language, isDark) else { return nil }
        storage[key] = value
        order.append(key)
        while order.count > Self.maxEntries {
            let oldest = order.removeFirst()
            storage[oldest] = nil
        }
        return value
    }

    nonisolated static func highlightWithHighlightr(
        code: String,
        language: String?,
        isDark: Bool
    ) async -> AttributedString? {
        await withCheckedContinuation { (continuation: CheckedContinuation<AttributedString?, Never>) in
            HighlightrEngine.shared.queue.async {
                continuation.resume(
                    returning: HighlightrEngine.shared.highlightSync(
                        code: code, language: language, isDark: isDark
                    )
                )
            }
        }
    }
}

/// 复用常驻 Highlightr / JSContext（串行队列访问，避免每个代码块新建实例）；
/// 深浅色切换时只调用 `setTheme`。
private final class HighlightrEngine: @unchecked Sendable {
    static let shared = HighlightrEngine()
    let queue = DispatchQueue(label: "com.fi2zz.feral.highlightr", qos: .userInitiated)

    private var highlighter: Highlightr?
    private var currentTheme: String?

    func highlightSync(code: String, language: String?, isDark: Bool) -> AttributedString? {
        if highlighter == nil {
            highlighter = Highlightr()
        }
        guard let highlighter else { return nil }
        let theme = isDark ? "atom-one-dark" : "xcode"
        if currentTheme != theme {
            guard highlighter.setTheme(to: theme) else { return nil }
            currentTheme = theme
        }
        guard let highlighted = highlighter.highlight(code, as: language ?? "plaintext") else {
            return nil
        }
        let mutable = NSMutableAttributedString(attributedString: highlighted)
        mutable.removeAttribute(.font, range: NSRange(location: 0, length: mutable.length))
        return AttributedString(mutable)
    }
}
