import Foundation

/// KAP ISO8601 时间解析与格式化（兼容无毫秒、毫秒/微秒小数秒及 `Z`/`+08:00`/`+0800`/`+08` 时区偏移）。
/// 每次调用使用局部 formatter 实例，不持有任何共享可变静态状态，保证并发安全。
public enum KimiDate {
    private static func makeISO8601Formatter(fractionalSeconds: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fractionalSeconds
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter
    }

    private static func makeOutputFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter
    }

    public static func parse(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        let fractional = makeISO8601Formatter(fractionalSeconds: true)
        let plain = makeISO8601Formatter(fractionalSeconds: false)
        if let date = fractional.date(from: value) ?? plain.date(from: value) {
            return date
        }
        return parseNormalized(value)
    }

    public static func optional(_ raw: String?) -> Date? {
        parse(raw)
    }

    /// 输出带 3 位毫秒的 UTC ISO8601 字符串（如 `2026-12-23T08:00:00.123Z`）。
    public static func format(_ date: Date) -> String {
        makeOutputFormatter().string(from: date)
    }

    public static func string(_ date: Date) -> String {
        format(date)
    }

    private static func parseNormalized(_ value: String) -> Date? {
        guard value.count >= 20 else { return nil }
        let start = value.startIndex
        func charAt(_ offset: Int) -> Character? {
            guard let idx = value.index(start, offsetBy: offset, limitedBy: value.endIndex),
                  idx < value.endIndex else { return nil }
            return value[idx]
        }
        guard charAt(4) == "-", charAt(7) == "-",
              let separator = charAt(10), separator == "T" || separator == "t" || separator == " ",
              charAt(13) == ":", charAt(16) == ":"
        else { return nil }

        let dateDigits = String(value.prefix(19))
        for offset in [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18] {
            guard let ch = charAt(offset), ch.isASCII, ch.isNumber else { return nil }
        }

        var cursor = value.index(start, offsetBy: 19)
        var millis = "000"
        if cursor < value.endIndex, value[cursor] == "." {
            cursor = value.index(after: cursor)
            let fractionStart = cursor
            while cursor < value.endIndex, value[cursor].isNumber {
                cursor = value.index(after: cursor)
            }
            let fraction = String(value[fractionStart..<cursor])
            guard (1...9).contains(fraction.count), fraction.allSatisfy(\.isASCII),
                  fraction.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 })
            else { return nil }
            let padded = fraction + String(repeating: "0", count: 3 - min(3, fraction.count))
            millis = String(padded.prefix(3))
        }

        var zone = String(value[cursor...])
        if zone == "z" { zone = "Z" }
        if zone != "Z" {
            // 规范化为 +HH:MM / -HH:MM 供 ISO8601DateFormatter 解析
            guard let sign = zone.first, sign == "+" || sign == "-" else { return nil }
            let body = String(zone.dropFirst())
            let digits = body.replacingOccurrences(of: ":", with: "")
            guard digits.count == 2 || digits.count == 4,
                  digits.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 })
            else { return nil }
            let hours = String(digits.prefix(2))
            let minutes = digits.count == 4 ? String(digits.suffix(2)) : "00"
            zone = "\(sign)\(hours):\(minutes)"
        }

        return makeISO8601Formatter(fractionalSeconds: true).date(from: "\(dateDigits).\(millis)\(zone)")
    }
}
