import Foundation

/// 存储大小的紧凑文案：0 B / 512 B / 1.5 KB / 23.4 MB。
public nonisolated enum StorageFormat {
    private static let units = ["B", "KB", "MB", "GB"]

    public static func text(for bytes: Int) -> String {
        var value = Double(max(bytes, 0))
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        if unit == 0 { return "\(Int(value)) B" }
        return String(format: "%.1f %@", value, units[unit])
    }
}
