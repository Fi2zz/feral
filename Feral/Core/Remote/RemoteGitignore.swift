import Foundation

/// 够用的 `.gitignore` 子集：注释、空行、`!` 反选、尾部 `/`、`*`/`?`/`**`。
/// 只处理项目根的一份；嵌套 `.gitignore` 留到后续。
nonisolated enum RemoteGitignore {
    struct Rule {
        let negated: Bool
        let directoryOnly: Bool
        let regex: NSRegularExpression
    }

    static func parse(_ text: String) -> [Rule] {
        text.components(separatedBy: .newlines).compactMap { line in
            var value = line.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, !value.hasPrefix("#") else { return nil }

            var negated = false
            if value.hasPrefix("!") {
                negated = true
                value.removeFirst()
            }
            var directoryOnly = false
            if value.hasSuffix("/") {
                directoryOnly = true
                value.removeLast()
            }
            var anchored = false
            if value.hasPrefix("/") {
                anchored = true
                value.removeFirst()
            }
            guard !value.isEmpty else { return nil }
            anchored = anchored || value.contains("/")

            let glob = regexSource(for: value)
            let prefix = anchored ? "^" : "(^|/)"
            let pattern = prefix + glob + "(?:/.*)?$"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return Rule(negated: negated, directoryOnly: directoryOnly, regex: regex)
        }
    }

    static func isIgnored(
        entry: RemoteFileEntry, directory: String, rules: [Rule]
    ) -> Bool {
        let path = entry.path.hasPrefix(directory + "/")
            ? String(entry.path.dropFirst(directory.count + 1))
            : entry.path
        return isIgnored(
            path: path,
            isDirectory: entry.isDirectory || entry.path.hasSuffix("/"),
            rules: rules
        )
    }

    static func isIgnored(
        path: String, isDirectory: Bool, rules: [Rule]
    ) -> Bool {
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !normalized.isEmpty else { return false }
        var ignored = false
        for rule in rules {
            // `python/` 只忽略目录；同名的普通文件不应被忽略。
            if rule.directoryOnly, !isDirectory, !normalized.contains("/") {
                continue
            }
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            if rule.regex.firstMatch(in: normalized, range: range) != nil {
                ignored = !rule.negated
            }
        }
        return ignored
    }

    private static func regexSource(for glob: String) -> String {
        var result = ""
        var index = glob.startIndex
        while index < glob.endIndex {
            let character = glob[index]
            switch character {
            case "*":
                let next = glob.index(after: index)
                if next < glob.endIndex, glob[next] == "*" {
                    result += ".*"
                    index = glob.index(after: next)
                } else {
                    result += "[^/]*"
                    index = next
                }
            case "?":
                result += "[^/]"
                index = glob.index(after: index)
            case "[":
                var cls = "["
                index = glob.index(after: index)
                if index < glob.endIndex, glob[index] == "!" {
                    cls += "^"
                    index = glob.index(after: index)
                }
                while index < glob.endIndex, glob[index] != "]" {
                    let c = glob[index]
                    cls += c == "\\" ? "\\\\" : String(c)
                    index = glob.index(after: index)
                }
                if index < glob.endIndex { index = glob.index(after: index) }
                result += cls + "]"
            default:
                result += NSRegularExpression.escapedPattern(for: String(character))
                index = glob.index(after: index)
            }
        }
        return result
    }
}
