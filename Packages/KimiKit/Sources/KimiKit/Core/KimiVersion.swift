import Foundation

/// 服务端 `server_version` 语义化数值版本（不要用恒为 `1.0.0` 的 `kimi_agent_protocol_version` 判断特性）。
public struct KimiVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// 解析 `2.10.2`、`v2.11`、`2.10.2-canary.1` 等形式；至少需 `major.minor` 两段数字。
    public init?(_ raw: String) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") {
            value = String(value.dropFirst())
        }
        if let suffixIndex = value.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            value = String(value[..<suffixIndex])
        }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false).prefix(3)
        guard parts.count >= 2 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard !part.isEmpty,
                  part.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 })
            else { return nil }
            return Int(part)
        }
        guard numbers.count == parts.count else { return nil }
        self.major = numbers[0]
        self.minor = numbers[1]
        self.patch = numbers.count >= 3 ? numbers[2] : 0
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: KimiVersion, rhs: KimiVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    public func atLeast(_ major: Int, _ minor: Int, _ patch: Int = 0) -> Bool {
        self >= KimiVersion(major: major, minor: minor, patch: patch)
    }
}
