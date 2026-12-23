import Foundation

/// 对齐官方客户端本地处理的 `/swarm` 内置命令（KAP `/prompts` 不解析斜杠文本）。
public enum KimiSwarmCommand: Equatable, Sendable {
    case toggle
    case enable
    case disable
    case run(String)

    public static func parse(_ raw: String) -> KimiSwarmCommand? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/swarm") else { return nil }
        if text.count > 6 {
            let after = text.index(text.startIndex, offsetBy: 6)
            guard text[after].isWhitespace else { return nil }
        }
        let rest = String(text.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.isEmpty { return .toggle }
        let mapped = ["on": KimiSwarmCommand.enable, "off": .disable][rest.lowercased()]
        if let mapped { return mapped }
        return .run(rest)
    }

    /// `.enable` → `true`，`.disable` → `false`（对应 profile `agent_config.swarm_mode`）；其余为 `nil`。
    public var enabledValue: Bool? {
        switch self {
        case .enable: return true
        case .disable: return false
        case .toggle, .run: return nil
        }
    }
}
