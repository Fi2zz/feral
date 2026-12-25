import Foundation

/// 日期文案。App 全中文，但系统是英文区域，`Date.formatted` 会渲染出
/// 「Aug 31」「Monday」这类英文，所以自己按 `zh_CN` 格式化，不依赖设备语言。
public enum DateFormat {
    private static let locale = Locale(identifier: "zh_CN")

    private static let monthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    private static let weekday: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = "EEEE"
        return formatter
    }()

    private static let full: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = "yyyy年M月d日 EEEE"
        return formatter
    }()

    private static let yearMonthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    private static let monthTitle: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = "yyyy年M月"
        return formatter
    }()

    /// 「9月29日」
    public static func monthDayText(_ date: Date) -> String { monthDay.string(from: date) }
    /// 「星期一」
    public static func weekdayText(_ date: Date) -> String { weekday.string(from: date) }
    /// 「2026年9月29日 星期二」
    public static func fullText(_ date: Date) -> String { full.string(from: date) }
    /// 「2026年9月29日」
    public static func yearMonthDayText(_ date: Date) -> String { yearMonthDay.string(from: date) }
    /// 「2026年9月」
    public static func monthTitleText(_ date: Date) -> String { monthTitle.string(from: date) }
    /// 「9/29」
    public static func shortText(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 0)/\(parts.day ?? 0)"
    }

    /// 「9/30 23:29」
    public static func shortDateTimeText(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(
            format: "%d/%d %02d:%02d",
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0
        )
    }
}
