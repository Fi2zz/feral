import Foundation

/// 危险 Shell 命令检测（移植自 Kimi `shellDanger.ts`：先把单双引号包裹文本替换为空格，再匹配 10 条正则）。
public enum KimiShellDanger {
    private struct Rule {
        let regex: NSRegularExpression
        let detail: String
        let label: String
    }

    private static let quoteRegex = try! NSRegularExpression(pattern: #""[^"]*"|'[^']*'"#, options: [])

    private static let rules: [Rule] = {
        let specs: [(String, String, String)] = [
            (#"\brm\s+(?:-[a-zA-Z]*[rf][a-zA-Z]*|--recursive|--force)\b"#, "rm -rf", "rm -rf 递归强制删除"),
            (#"\bsudo\b"#, "sudo", "sudo 提权执行"),
            (#"\bmkfs(?:\.[a-z0-9]+)?\b"#, "mkfs", "mkfs 格式化文件系统"),
            (#"\bdd\b[^|;&]*\bof="#, "dd of=…", "dd of= 直接写盘"),
            (#">\s*\/dev\/(?:sd|nvme|disk|hd)"#, "> /dev/…", "> /dev/… 覆写磁盘设备"),
            (#":\(\)\s*\{"#, "fork bomb", "fork bomb 进程炸弹"),
            (#"\bgit\s+push\b[^|;&]*(?:--force(?:-with-lease)?\b|\s-f\b)"#, "git push --force", "git push --force 强制推送"),
            (#"\bchmod\s+(?:-[a-zA-Z]+\s+)*777\b"#, "chmod 777", "chmod 777 开放全部权限"),
            (#"\b(?:curl|wget)\b[^|;&]*\|\s*(?:sudo\s+)?(?:ba|z)?sh\b"#, "curl | sh", "curl/wget 管道执行远程脚本"),
            (#"\b(?:shutdown|reboot|poweroff|halt)\b"#, "shutdown / reboot", "shutdown/reboot 关机或重启"),
        ]
        return specs.map { pattern, detail, label in
            Rule(
                regex: try! NSRegularExpression(pattern: pattern, options: []),
                detail: detail,
                label: label
            )
        }
    }()

    /// 返回命中的中文描述标签数组（按规则固定顺序，每条规则至多出现一次，无命中返回空数组）。
    public static func warnings(in command: String) -> [String] {
        matchedRules(in: command).map(\.label)
    }

    /// 返回命中的官方英文 `detail` 标识数组（与 `warnings` 下标一一对应）。
    public static func officialDetails(in command: String) -> [String] {
        matchedRules(in: command).map(\.detail)
    }

    /// 单条首个命中的英文 detail（对应官方 `detectShellDanger` 返回值）。
    public static func firstDetail(in command: String) -> String? {
        let bare = stripQuoted(in: command)
        for rule in rules where matches(rule.regex, in: bare) {
            return rule.detail
        }
        return nil
    }

    private static func matchedRules(in command: String) -> [Rule] {
        let bare = stripQuoted(in: command)
        return rules.filter { matches($0.regex, in: bare) }
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func stripQuoted(in command: String) -> String {
        let range = NSRange(location: 0, length: (command as NSString).length)
        return quoteRegex.stringByReplacingMatches(
            in: command, options: [], range: range, withTemplate: " "
        )
    }
}
