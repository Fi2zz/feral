import Foundation

public struct KimiCronJob: Sendable, Equatable {
    public var id: String
    public var cron: String
    public var humanSchedule: String?
    public var nextFireAt: String?
    public var recurring: Bool?
    public var prompt: String?
    public var stale: Bool?
    public var ageDays: Double?

    public init(
        id: String = "",
        cron: String = "",
        humanSchedule: String? = nil,
        nextFireAt: String? = nil,
        recurring: Bool? = nil,
        prompt: String? = nil,
        stale: Bool? = nil,
        ageDays: Double? = nil
    ) {
        self.id = id
        self.cron = cron
        self.humanSchedule = humanSchedule
        self.nextFireAt = nextFireAt
        self.recurring = recurring
        self.prompt = prompt
        self.stale = stale
        self.ageDays = ageDays
    }

    public var nextFireAtDate: Date? {
        KimiDate.parse(nextFireAt)
    }
}

/// 解析 `CronCreate` / `CronList` / `CronDelete` 工具文本输出（与官方 `parseCronToolResult.ts` 对齐并做客户端容错增强）。
public enum KimiCronParser {
    private static let knownKeys: Set<String> = [
        "id", "cron", "humanSchedule", "recurring", "nextFireAt", "prompt", "ageDays", "stale",
    ]

    private static let fieldRegex = try! NSRegularExpression(
        pattern: #"^([A-Za-z][A-Za-z0-9_]*): (.*)$"#, options: []
    )
    private static let headerRegex = try! NSRegularExpression(
        pattern: #"^cron_jobs:\s*(\d+)$"#, options: []
    )
    private static let deleteRegex = try! NSRegularExpression(
        pattern: #"^Deleted cron job (\S+)\.$"#, options: []
    )

    /// 同时支持：
    /// - `CronList`：`cron_jobs: N` 头 + `---` 分隔的多个块（`N == 0` 或无合法块返回 `[]`）。
    /// - `CronCreate`：无 `cron_jobs:` 头的单块 `id:` / `cron:` 字段。
    public static func parse(_ text: String) -> [KimiCronJob] {
        let lines = normalizedLines(text)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        if let headerIndex = firstHeaderIndex(lines) {
            let trimmedLine = lines[headerIndex].trimmingCharacters(in: .whitespaces)
            let trimmedNS = trimmedLine as NSString
            if let match = headerRegex.firstMatch(in: trimmedLine, options: [], range: NSRange(location: 0, length: trimmedNS.length)),
               Int(trimmedNS.substring(with: match.range(at: 1))) == 0 {
                return []
            }

            let rest = Array(lines[(headerIndex + 1)...])
            var blocks: [[String]] = []
            var current: [String] = []
            for line in rest {
                if line.trimmingCharacters(in: .whitespaces) == "---" {
                    blocks.append(current)
                    current = []
                } else {
                    current.append(line)
                }
            }
            blocks.append(current)

            return blocks.compactMap { block in
                buildJob(from: parseFields(block))
            }
        }

        let fields = parseFields(lines)
        return buildJob(from: fields).map { [$0] } ?? []
    }

    /// `CronCreate` 单块解析便利入口（返回第一个有效任务）。
    public static func parseCreate(_ text: String) -> KimiCronJob? {
        parse(text).first
    }

    /// 解析单行 `Deleted cron job <id>.` 返回 `<id>`，不匹配返回 `nil`。
    public static func parseDeletedID(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ns = trimmed as NSString
        guard let match = deleteRegex.firstMatch(
            in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)
        ) else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    public static func parseDeletedIDs(_ text: String) -> [String] {
        normalizedLines(text).compactMap { parseDeletedID($0) }
    }

    // MARK: - Private

    private static func normalizedLines(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n") {
            lines.removeLast()
        }
        return lines
    }

    private static func firstHeaderIndex(_ lines: [String]) -> Int? {
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let ns = trimmed as NSString
            if headerRegex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) != nil {
                return idx
            }
            return nil
        }
        return nil
    }

    private static func parseFields(_ lines: [String]) -> [String: String] {
        var fields: [String: String] = [:]
        var lastKey: String?

        for line in lines {
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let match = fieldRegex.firstMatch(in: line, options: [], range: range) {
                let key = ns.substring(with: match.range(at: 1))
                if knownKeys.contains(key) {
                    fields[key] = ns.substring(with: match.range(at: 2))
                    lastKey = key
                    continue
                }
            }
            // 非 `key: value` 行或未知 key 行并入上一个已知 key（支持多行 prompt）
            if let lastKey {
                fields[lastKey] = (fields[lastKey] ?? "") + "\n" + line
            }
        }

        for (key, raw) in fields {
            var value = raw
            while value.hasSuffix("\n") {
                value.removeLast()
            }
            fields[key] = value
        }
        return fields
    }

    private static func buildJob(from fields: [String: String]) -> KimiCronJob? {
        guard let id = nonBlank(fields["id"]), let cron = nonBlank(fields["cron"]) else { return nil }
        let rawNext = nonBlank(fields["nextFireAt"])?.trimmingCharacters(in: .whitespaces)
        let nextFireAt = (rawNext == nil || rawNext?.lowercased() == "null") ? nil : rawNext

        let rawAge = fields["ageDays"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedAge = rawAge.flatMap { Double($0) }

        return KimiCronJob(
            id: id,
            cron: cron,
            humanSchedule: nonBlank(fields["humanSchedule"]),
            nextFireAt: nextFireAt,
            recurring: parseBool(fields["recurring"]),
            prompt: decodePrompt(fields["prompt"]),
            stale: parseBool(fields["stale"]),
            ageDays: (parsedAge?.isFinite == true) ? parsedAge : nil
        )
    }

    private static func decodePrompt(_ raw: String?) -> String? {
        guard let value = nonBlank(raw) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2,
           let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded
        }
        return value
    }

    private static func parseBool(_ raw: String?) -> Bool? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : value
    }
}
