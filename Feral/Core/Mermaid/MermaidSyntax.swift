import Foundation

/// 判断 Markdown 代码块是不是 Mermaid 图表。
nonisolated enum MermaidSyntax {
    /// 需要交给 Pele 渲染的源码；不是 Mermaid 代码块时返回 nil。
    ///
    /// 语言标记忽略大小写和首尾空白；内容原样返回，缩进和换行会影响图表布局。
    static func source(language: String?, content: String) -> String? {
        guard let language,
              language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "mermaid"
        else {
            return nil
        }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return content
    }
}
