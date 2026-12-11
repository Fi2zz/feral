import Foundation

/// 从一段文字里找第一个可展示的链接。
///
/// `NSDataDetector` 会把 bundle id / 钥匙串 service 里的 `com.fi` 当成裸域名
/// （`com.fi2zz.feral` → `http://com.fi`）。这里要求匹配边界不落在更长的
/// 标识符里，跳过这种假阳性。
enum LinkDetector {
    static func firstURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let full = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in detector.matches(in: text, range: full) {
            guard let url = match.url, !isInsideIdentifier(match.range, in: text) else { continue }
            return url
        }
        return nil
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
