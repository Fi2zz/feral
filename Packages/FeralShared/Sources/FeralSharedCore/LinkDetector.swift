import Foundation

/// 从一段文字里找第一个可展示的链接。
///
/// `NSDataDetector` 会把代码标识符 / 文件名里的后缀当成域名：
/// `com.fi2zz.feral` → `http://com.fi`，`ExerciseLocalizedView.id` →
/// `http://ExerciseLocalizedView.id`。这里两层过滤：
/// 1. 匹配边界不能落在更长的标识符里；
/// 2. 不带 scheme / `www.` 的裸域名不能长得像 `Type.member` 或 `file.ext`。
public enum LinkDetector {
    /// 既是域名后缀、又常出现在代码里的 TLD（属性访问 / 文件扩展名）。
    private static let codeLikeTLDs: Set<String> = ["id", "info", "rs", "cc", "pl", "so"]

    public static func firstURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        for match in detector.matches(in: text, range: full) {
            guard let url = match.url else { continue }
            let candidate = ns.substring(with: match.range)
            guard !isInsideIdentifier(match.range, in: text),
                  !isBareIdentifierLike(candidate) else { continue }
            return url
        }
        return nil
    }

    /// 没有显式 `scheme://` 或 `www.` 时，像 `ExerciseLocalizedView.id`、
    /// `user.id`、`main.rs` 这样的 token 其实是代码而不是网址。
    private static func isBareIdentifierLike(_ candidate: String) -> Bool {
        let lowercased = candidate.lowercased()
        if lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://")
            || lowercased.hasPrefix("www.") {
            return false
        }

        let hostEnd = candidate.firstIndex(where: { "/?#:".contains($0) }) ?? candidate.endIndex
        let host = candidate[..<hostEnd]
        guard let dot = host.lastIndex(of: ".") else { return false }
        let tld = host[host.index(after: dot)...].lowercased()
        if codeLikeTLDs.contains(tld) { return true }

        // 域名标签里出现内部大写（CamelCase / 全大写），更像代码标识符。
        var isLabelStart = true
        for character in host {
            if character == "." {
                isLabelStart = true
                continue
            }
            if !isLabelStart, character.isUppercase { return true }
            isLabelStart = false
        }
        return false
    }

    private static func isInsideIdentifier(_ range: NSRange, in text: String) -> Bool {
        let ns = text as NSString
        guard range.location >= 0, range.location + range.length <= ns.length else { return true }

        let after = range.location + range.length
        if after < ns.length {
            let next = ns.substring(with: NSRange(location: after, length: 1))
            if isIdentifierCharacter(next) { return true }
            // `com.fi.zz` 这类更长的裸域名也跳过；句子末尾的句号不算。
            if next == "." {
                let following = after + 1
                if following < ns.length,
                   isIdentifierCharacter(ns.substring(with: NSRange(location: following, length: 1))) {
                    return true
                }
            }
        }

        if range.location > 0 {
            let previous = ns.substring(with: NSRange(location: range.location - 1, length: 1))
            if isIdentifierCharacter(previous) { return true }
        }
        return false
    }

    private static func isIdentifierCharacter(_ character: String) -> Bool {
        if character == "-" || character == "_" { return true }
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return false
        }
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A:
            return true
        default:
            return false
        }
    }
}
